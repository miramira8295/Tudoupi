import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { webview } from '@kit.ArkWeb';
import { decodePlayer, READ_PLAYER } from './OfficialPlayer';
import { DownloadLibrary } from './DownloadLibrary';

function decodedArray(reply: string): Array<number | boolean> {
  return JSON.parse(reply.startsWith('"') ? JSON.parse(reply) as string : reply) as Array<number | boolean>;
}

export class VideoDownload {
  private cancelled: boolean = false;
  private tempPath: string;
  private library: DownloadLibrary;

  constructor(context: common.UIAbilityContext) {
    this.library = new DownloadLibrary(context);
    this.tempPath = this.library.folder + '/' + util.generateRandomUUID() + '.part';
  }

  cancel(): void {
    this.cancelled = true;
  }

  private async collect(controller: webview.WebviewController, progress: (percent: number) => void): Promise<number> {
    const file = await fs.open(this.tempPath, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC)
      .catch((error: BusinessError) => {
        throw new Error('Cannot create temp file: ' + (error.message ?? `${error.code}`));
      });
    let duration = 0;
    let offset = 0;
    let collected = 0;
    let updatedAt = Date.now();
    let started = false;
    try {
      while (!this.cancelled) {
        const sample = decodePlayer(await controller.runJavaScript(READ_PLAYER).catch(() => ''));
        if (sample?.error) {
          throw new Error('Video source unavailable');
        }
        duration = sample?.duration || duration;
        if (duration > 0 && Number.isFinite(duration)) {
          for (let index = 0; index < 5 && !this.cancelled; index++) {
            const packet = decodedArray(await controller.runJavaScript(
              'JSON.stringify(window.qtubeRollingProbe?.next(' + duration.toString() + ') ?? [])'));
            const size = Number(packet[0]);
            if (size === 0 && packet[3] === true && started) {
              return duration;
            }
            if (!Number.isInteger(size) || size <= 0 || size > 12 * 1024 * 1024) {
              break;
            }
            if (!started && packet[2] !== true) {
              throw new Error('Missing MP4 initialization');
            }
            for (let start = 0; start < size && !this.cancelled; start += 128 * 1024) {
              const length = Math.min(128 * 1024, size - start);
              const bytes = (await controller.runJavaScriptExt('window.qtubeRollingProbe.read(' +
                start.toString() + ',' + length.toString() + ')')).getArrayBuffer();
              if (bytes.byteLength !== length || await fs.write(file.fd, bytes, { offset }) !== length) {
                throw new Error('Incomplete video write');
              }
              offset += length;
            }
            if (this.cancelled) {
              return 0;
            }
            await controller.runJavaScript('window.qtubeRollingProbe.commit()');
            started = true;
            updatedAt = Date.now();
            collected += Number(packet[1]);
            progress(Math.min(99, Math.floor(collected * 100 / duration)));
            if (packet[3] === true) {
              return duration;
            }
          }
          if (started) {
            await controller.runJavaScript('window.qtubeIdleSource?.();window.qtubeRollingProbe?.requestMore(' +
              collected.toString() + ',' + duration.toString() + ')');
          }
        }
        if (Date.now() - updatedAt >= 30000) {
          throw new Error('Media data stopped');
        }
        await new Promise<void>(resolve => { setTimeout(resolve, 450); });
      }
      return 0;
    } catch (error) {
      const err = error as BusinessError;
      throw new Error(err.message ?? String(error));
    } finally {
      await fs.close(file).catch(() => {});
    }
  }

  async save(controller: webview.WebviewController, id: string, title: string, channel: string,
    progress: (percent: number) => void): Promise<boolean> {
    try {
      if (!await fs.access(this.library.folder).catch(() => false)) {
        await fs.mkdir(this.library.folder, true).catch(async (error: Error) => {
          if (!await fs.access(this.library.folder).catch(() => false)) {
            throw error;
          }
        });
      }
      const duration = await this.collect(controller, progress);
      if (this.cancelled || duration <= 0) {
        return false;
      }
      progress(100);
      await this.library.save(this.tempPath, id, title || 'YouTube 视频', channel, duration);
      return true;
    } finally {
      await fs.unlink(this.tempPath).catch(() => {});
    }
  }
}
