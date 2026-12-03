import { hilog as systemHilog, FaultLogger } from '@kit.PerformanceAnalysisKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';

const MAX_LOG_BYTES = 1024 * 1024;
const MAX_RING_LINES = 2000;
const MAX_FAULT_LOG_CHARS = 65536;

/** 将 hilog 的 %{public}s / %d 等指令替换为实际参数值，生成落盘文本。 */
function formatHilogMessage(format: string, args: Array<Object>): string {
  let index = 0;
  return format.replace(/%\{(?:public|private)\}[sdifxXoFeEgGaAc]|%[sdifxXoFeEgGaAc]/g,
    (): string => {
      if (index >= args.length) {
        return '';
      }
      const arg = args[index++];
      return arg === null || arg === undefined ? '' : String(arg);
    });
}

function padNumber(value: number, width: number): string {
  return value.toString().padStart(width, '0');
}

function logTimestamp(): string {
  const now = new Date();
  return padNumber(now.getMonth() + 1, 2) + '-' + padNumber(now.getDate(), 2) + ' ' +
    padNumber(now.getHours(), 2) + ':' + padNumber(now.getMinutes(), 2) + ':' +
    padNumber(now.getSeconds(), 2) + '.' + padNumber(now.getMilliseconds(), 3);
}

/**
 * 滚动日志存储。
 * - 内存环形缓冲始终保留最近 MAX_RING_LINES 行，保证未开启“记录日志”时导出也不会是空的。
 * - “记录日志”开启后，日志同时落盘到 current.log（写满 1MB 轮转为 previous.log，最多两代）。
 * - readAll 通过行号合并磁盘与内存尾部，既不丢最新日志也不产生重复行。
 */
class RollingLogStore {
  private dir: string = '';
  private currentPath: string = '';
  private previousPath: string = '';
  private bytes: number = 0;
  private ring: string[] = [];
  private ringSeq: number[] = [];
  private seq: number = 0;
  private lastDiskSeq: number = 0;
  private recording: boolean = false;

  init(context: common.Context): void {
    if (this.dir) {
      return;
    }
    try {
      const dir = context.cacheDir + '/applog';
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir);
      }
      this.dir = dir;
      this.currentPath = dir + '/current.log';
      this.previousPath = dir + '/previous.log';
      this.bytes = fs.accessSync(this.currentPath) ? fs.statSync(this.currentPath).size : 0;
    } catch (_) {
      // 文件系统不可用时保持内存缓冲。
    }
  }

  startRecording(): void {
    if (this.recording) {
      return;
    }
    this.recording = true;
    if (this.dir) {
      // 轮转旧日志，保证本次记录会话从干净的 current.log 开始。
      this.rotate();
    }
  }

  stopRecording(): void {
    this.recording = false;
  }

  isRecording(): boolean {
    return this.recording;
  }

  append(level: string, line: string): void {
    this.seq++;
    // 未开启记录时只保留警告/错误，控制内存占用；开启后全量进环形缓冲。
    if (this.recording || level === 'W' || level === 'E') {
      this.ring.push(line);
      this.ringSeq.push(this.seq);
      if (this.ring.length > MAX_RING_LINES) {
        this.ring.shift();
        this.ringSeq.shift();
      }
    }
    if (!this.recording || !this.dir) {
      return;
    }
    this.write(line);
  }

  readAll(): string {
    const parts: string[] = [];
    if (this.dir) {
      try {
        if (fs.accessSync(this.previousPath)) {
          parts.push(fs.readTextSync(this.previousPath));
        }
      } catch (_) {
      }
      try {
        if (fs.accessSync(this.currentPath)) {
          parts.push(fs.readTextSync(this.currentPath));
        }
      } catch (_) {
      }
    }
    const tail: string[] = [];
    for (let i = 0; i < this.ring.length; i++) {
      if (this.ringSeq[i] > this.lastDiskSeq) {
        tail.push(this.ring[i]);
      }
    }
    const diskText = parts.join('\n');
    if (diskText.length === 0) {
      return tail.join('\n');
    }
    if (tail.length === 0) {
      return diskText;
    }
    return diskText + '\n' + tail.join('\n');
  }

  clear(): void {
    this.ring = [];
    this.ringSeq = [];
    this.seq = 0;
    this.lastDiskSeq = 0;
    this.bytes = 0;
    if (!this.dir) {
      return;
    }
    const paths: string[] = [this.previousPath, this.currentPath];
    for (const path of paths) {
      try {
        if (fs.accessSync(path)) {
          fs.unlinkSync(path);
        }
      } catch (_) {
      }
    }
  }

  private write(line: string): void {
    try {
      const file = fs.openSync(this.currentPath, fs.OpenMode.APPEND | fs.OpenMode.CREATE);
      fs.writeSync(file.fd, line + '\n');
      fs.closeSync(file);
      this.lastDiskSeq = this.seq;
      this.bytes += line.length + 1;
      if (this.bytes >= MAX_LOG_BYTES) {
        this.rotate();
      }
    } catch (_) {
      // 落盘失败不影响业务，该行仍保留在内存环形缓冲中。
    }
  }

  private rotate(): void {
    try {
      if (fs.accessSync(this.previousPath)) {
        fs.unlinkSync(this.previousPath);
      }
      fs.renameSync(this.currentPath, this.previousPath);
    } catch (_) {
    }
    this.bytes = 0;
  }
}

interface AppHilogApi {
  debug(domain: number, tag: string, format: string, ...args: Array<Object>): void;
  info(domain: number, tag: string, format: string, ...args: Array<Object>): void;
  warn(domain: number, tag: string, format: string, ...args: Array<Object>): void;
  error(domain: number, tag: string, format: string, ...args: Array<Object>): void;
}

const store: RollingLogStore = new RollingLogStore();

function record(level: string, tag: string, message: string): void {
  store.append(level, logTimestamp() + ' ' + level + '/' + tag + ': ' + message);
}

/** EntryAbility 启动时调用，初始化日志目录并回放缓冲中的早期日志。 */
export function initAppHilog(context: common.Context): void {
  store.init(context);
}

/** 读取全部落盘日志（previous + current，按时间顺序）。 */
export function readAppHilog(): string {
  return store.readAll();
}

/** 清空全部日志文件。 */
export function clearAppHilog(): void {
  store.clear();
}

/** 开始记录本次会话日志（会先轮转旧日志）。 */
export function startAppHilogRecording(): void {
  store.startRecording();
}

/** 停止记录日志。 */
export function stopAppHilogRecording(): void {
  store.stopRecording();
}

/** 当前是否正在记录日志。 */
export function isAppHilogRecording(): boolean {
  return store.isRecording();
}

/**
 * 单条 native(C++)诊断日志：由 setDiagLogListener 桥接回 ArkTS。
 * 'W' 级别保证未开启“记录日志”时也进入环形缓冲，黑屏排查可随时导出。
 */
export function recordNativeDiagLog(line: string): void {
  record('W', 'NativeDiag', line);
}

/** 单条本应用故障日志（faultlogger）：面板摘要行 + 导出全文。 */
export interface SelfFaultLog {
  summaryLine: string;
  fullText: string;
}

function faultKindName(type: FaultLogger.FaultType): string {
  if (type === FaultLogger.FaultType.JS_CRASH) {
    return 'JS_CRASH';
  }
  if (type === FaultLogger.FaultType.CPP_CRASH) {
    return 'CPP_CRASH';
  }
  if (type === FaultLogger.FaultType.APP_FREEZE) {
    return 'APP_FREEZE';
  }
  return 'FAULT_' + type.toString();
}

function formatFaultSummary(info: FaultLogger.FaultLogInfo): string {
  const date = new Date(info.timestamp);
  const when = date.getFullYear() + '-' + padNumber(date.getMonth() + 1, 2) + '-' + padNumber(date.getDate(), 2) +
    ' ' + padNumber(date.getHours(), 2) + ':' + padNumber(date.getMinutes(), 2) + ':' +
    padNumber(date.getSeconds(), 2);
  const brief = info.summary.replace(/\s+/g, ' ').trim();
  return when + ' E/FaultLogger: ' + faultKindName(info.type) + ' reason=' + info.reason +
    ' module=' + info.module + ' summary=' + brief;
}

function capFaultText(text: string): string {
  if (text.length <= MAX_FAULT_LOG_CHARS) {
    return text;
  }
  return text.slice(0, MAX_FAULT_LOG_CHARS) + '\n... (截断，全文超过 ' + MAX_FAULT_LOG_CHARS.toString() + ' 字符)';
}

/** 查询本应用最近的崩溃/冻屏故障日志（最多 10 条，供日志面板与导出共用）。 */
export async function readSelfFaultLogs(): Promise<SelfFaultLog[]> {
  const result: SelfFaultLog[] = [];
  try {
    const logs: Array<FaultLogger.FaultLogInfo> =
      await FaultLogger.query(FaultLogger.FaultType.NO_SPECIFIC);
    for (const info of logs) {
      const entry: SelfFaultLog = {
        summaryLine: formatFaultSummary(info),
        fullText: capFaultText(info.fullLog)
      };
      result.push(entry);
    }
  } catch (_) {
    // faultlogger 服务不可用时视为无故障日志。
  }
  return result;
}

/** 把应用日志与故障日志合并写入临时文件，返回路径供导出复制。 */
export async function exportAppHilog(context: common.Context, faults: SelfFaultLog[]): Promise<string> {
  const path = context.cacheDir + '/app-diagnostics.log';
  const sections: string[] = [];
  const appLogs = store.readAll().trim();
  if (appLogs.length > 0) {
    sections.push('=== 应用日志 ===\n' + appLogs);
  }
  if (faults.length > 0) {
    const blocks: string[] = [];
    for (const fault of faults) {
      blocks.push(fault.summaryLine + '\n' + fault.fullText);
    }
    sections.push('=== 故障日志（faultlogger，最近 ' + faults.length.toString() + ' 条） ===\n' +
      blocks.join('\n\n--------\n\n'));
  }
  try {
    const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    fs.writeSync(file.fd, sections.join('\n\n'));
    fs.closeSync(file);
  } catch (_) {
  }
  return path;
}

/**
 * 与系统 hilog 同签名的替换模块：调用点无需任何改动，
 * 日志同时输出到系统 hilog 和应用内滚动文件。
 */
class AppHilog implements AppHilogApi {
  debug(domain: number, tag: string, format: string, ...args: Array<Object>): void {
    systemHilog.debug(domain, tag, format, ...args);
    record('D', tag, formatHilogMessage(format, args));
  }

  info(domain: number, tag: string, format: string, ...args: Array<Object>): void {
    systemHilog.info(domain, tag, format, ...args);
    record('I', tag, formatHilogMessage(format, args));
  }

  warn(domain: number, tag: string, format: string, ...args: Array<Object>): void {
    systemHilog.warn(domain, tag, format, ...args);
    record('W', tag, formatHilogMessage(format, args));
  }

  error(domain: number, tag: string, format: string, ...args: Array<Object>): void {
    systemHilog.error(domain, tag, format, ...args);
    record('E', tag, formatHilogMessage(format, args));
  }
}

export const hilog: AppHilogApi = new AppHilog();
