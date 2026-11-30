import { hilog as systemHilog } from '@kit.PerformanceAnalysisKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';

const MAX_LOG_BYTES = 1024 * 1024;
const MAX_PENDING_LINES = 600;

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

/** 滚动日志文件：current.log 写满 1MB 后轮转为 previous.log，最多保留两代。 */
class RollingLogStore {
  private dir: string = '';
  private currentPath: string = '';
  private previousPath: string = '';
  private bytes: number = 0;
  private pending: string[] = [];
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
      const backlog = this.pending;
      this.pending = [];
      for (const line of backlog) {
        this.write(line);
      }
    } catch (_) {
      // 文件系统不可用时保持内存缓冲。
    }
  }

  startRecording(): void {
    if (this.recording) {
      return;
    }
    this.recording = true;
    this.pending = [];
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

  append(line: string): void {
    if (!this.recording) {
      return;
    }
    if (!this.dir) {
      this.pending.push(line);
      if (this.pending.length > MAX_PENDING_LINES) {
        this.pending.shift();
      }
      return;
    }
    this.write(line);
  }

  readAll(): string {
    if (!this.dir) {
      return this.pending.join('\n');
    }
    const parts: string[] = [];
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
    return parts.length ? parts.join('\n') : this.pending.join('\n');
  }

  clear(): void {
    this.pending = [];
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
      this.bytes += line.length + 1;
      if (this.bytes >= MAX_LOG_BYTES) {
        this.rotate();
      }
    } catch (_) {
      // 落盘失败不影响业务。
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
  store.append(logTimestamp() + ' ' + level + '/' + tag + ': ' + message);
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

/** 把全部日志合并写入临时文件，返回路径供导出复制。 */
export function exportAppHilog(context: common.Context): string {
  const path = context.cacheDir + '/qtube-diagnostics.log';
  try {
    const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    fs.writeSync(file.fd, store.readAll());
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
