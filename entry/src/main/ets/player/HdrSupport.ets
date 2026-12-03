import { display } from '@kit.ArkUI';
import { hdrCapability } from '@kit.ArkGraphics2D';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '../utils/AppHilog';

const TAG = 'HdrSupport';

/** 屏幕视频 HDR 能力与 mpv 色彩参数映射；屏幕能力进程内只查询一次。 */
export class HdrSupport {
  private static screenFormats: hdrCapability.HDRFormat[] | null = null;

  private static screenHdrFormats(): hdrCapability.HDRFormat[] {
    if (HdrSupport.screenFormats === null) {
      try {
        HdrSupport.screenFormats = display.getDefaultDisplaySync().hdrFormats;
      } catch (error) {
        const err = error as BusinessError;
        hilog.warn(0x0, TAG, 'query display hdrFormats failed: %{public}s',
          err.message ?? String(error));
        HdrSupport.screenFormats = [];
      }
    }
    return HdrSupport.screenFormats;
  }

  /** 屏幕是否支持任一视频 HDR 格式（HDR10 / HLG / HDR Vivid / AIHDR）。 */
  static screenSupportsVideoHdr(): boolean {
    return HdrSupport.screenHdrFormats().some((format: hdrCapability.HDRFormat) =>
      format === hdrCapability.HDRFormat.VIDEO_HLG ||
      format === hdrCapability.HDRFormat.VIDEO_HDR10 ||
      format === hdrCapability.HDRFormat.VIDEO_HDR_VIVID ||
      format === hdrCapability.HDRFormat.VIDEO_AIHDR);
  }

  /** mpv video-params/gamma / video-target-params/gamma 取值是否为 HDR 传递函数（PQ / HLG）。 */
  static isHdrTransfer(gamma: string): boolean {
    return gamma === 'smpte2084' || gamma === 'arib-std-b67' ||
      gamma === 'pq' || gamma === 'hlg';
  }

  /** mpv gamma 取值 → 展示名。 */
  static transferLabel(gamma: string): string {
    if (gamma === 'smpte2084' || gamma === 'pq') {
      return 'HDR10';
    }
    if (gamma === 'arib-std-b67' || gamma === 'hlg') {
      return 'HLG';
    }
    return 'SDR';
  }
}
