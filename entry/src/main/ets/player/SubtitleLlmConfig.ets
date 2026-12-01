/*
 * 字幕 LLM 翻译配置（OpenAI 兼容端点，用户自带 key）。
 * 参考YourPipe LlmTranslateConfig：默认 DeepSeek，key 由用户在设置页填入。
 * 未配置 key 时 isReady() 为 false，字幕翻译回退 gtx 免费端点。
 */

import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { hilog } from '../utils/AppHilog';

const KEY_BASE_URL = 'cfg_subtitle_llm_base_url';
const KEY_MODEL = 'cfg_subtitle_llm_model';
const KEY_API_KEY = 'cfg_subtitle_llm_api_key';

export class SubtitleLlmConfig {
  private static store?: preferences.Preferences;
  /** 配置修改版本号：设置页保存后 +1，运行中的翻译任务据此作废。 */
  private static revision: number = 0;

  baseUrl: string = 'https://api.siliconflow.cn';
  model: string = 'THUDM/GLM-4-9B-0414';
  apiKey: string = '';

  /** 在 EntryAbility 启动时调用，初始化同步偏好存储。 */
  static init(context: common.UIAbilityContext): void {
    if (SubtitleLlmConfig.store) {
      return;
    }
    try {
      SubtitleLlmConfig.store = preferences.getPreferencesSync(context, { name: 'qtube-subtitles' });
    } catch (e) {
      hilog.warn(0x0, 'QtubeSubtitles', 'subtitle llm preferences unavailable: %{public}s',
        e instanceof Error ? e.message : String(e));
    }
  }

  static getRevision(): number {
    return SubtitleLlmConfig.revision;
  }

  static load(): SubtitleLlmConfig {
    const cfg = new SubtitleLlmConfig();
    const store = SubtitleLlmConfig.store;
    if (!store) {
      return cfg;
    }
    try {
      cfg.baseUrl = store.getSync(KEY_BASE_URL, cfg.baseUrl) as string;
      cfg.model = store.getSync(KEY_MODEL, cfg.model) as string;
      cfg.apiKey = store.getSync(KEY_API_KEY, cfg.apiKey) as string;
    } catch (e) {
      hilog.warn(0x0, 'QtubeSubtitles', 'subtitle llm config load failed: %{public}s',
        e instanceof Error ? e.message : String(e));
    }
    return cfg;
  }

  snapshot(): SubtitleLlmConfig {
    const copy = new SubtitleLlmConfig();
    copy.baseUrl = this.baseUrl;
    copy.model = this.model;
    copy.apiKey = this.apiKey;
    return copy;
  }

  /** 配置变更后调用：替换单例并持久化。 */
  static update(next: SubtitleLlmConfig): void {
    SubtitleLlmConfig.revision++;
    const store = SubtitleLlmConfig.store;
    if (!store) {
      return;
    }
    try {
      store.putSync(KEY_BASE_URL, next.baseUrl.trim());
      store.putSync(KEY_MODEL, next.model.trim());
      store.putSync(KEY_API_KEY, next.apiKey.trim());
    } catch (e) {
      hilog.warn(0x0, 'QtubeSubtitles', 'subtitle llm config persist failed: %{public}s',
        e instanceof Error ? e.message : String(e));
    }
    store.flush().catch(() => {
      hilog.warn(0x0, 'QtubeSubtitles', 'subtitle llm preferences flush failed');
    });
  }

  isReady(): boolean {
    return this.baseUrl.trim().length > 0 && this.model.trim().length > 0 && this.apiKey.trim().length > 0;
  }
}
