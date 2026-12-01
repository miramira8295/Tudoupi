import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { relationalStore } from '@kit.ArkData';
import { hilog } from '../utils/AppHilog';
import { WatchCommentsPage } from './WatchDetails';

const RETENTION_MS = 7 * 24 * 60 * 60 * 1000;

export class CommentCache {
  private db: Promise<relationalStore.RdbStore>;

  constructor(context: common.UIAbilityContext) {
    this.db = this.open(context);
  }

  private async open(context: common.UIAbilityContext): Promise<relationalStore.RdbStore> {
    try {
      const db = await relationalStore.getRdbStore(context, {
        name: 'watch_comments.db',
        securityLevel: relationalStore.SecurityLevel.S1
      });
      await db.executeSql('CREATE TABLE IF NOT EXISTS comment_pages (' +
        'video_id TEXT NOT NULL, thread_id TEXT NOT NULL, saved_at INTEGER NOT NULL, ' +
        'page TEXT NOT NULL, PRIMARY KEY (video_id, thread_id))');
      await db.executeSql('DELETE FROM comment_pages WHERE saved_at < ?', [Date.now() - RETENTION_MS]);
      return db;
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(0x0, 'CommentCache', 'open db failed: %{public}s', err.message ?? String(error));
      throw new Error(err.message ?? String(error));
    }
  }

  async read(videoId: string, threadId: string): Promise<WatchCommentsPage | undefined> {
    try {
      const db = await this.db;
      const rows = await db.querySql('SELECT page FROM comment_pages WHERE video_id = ? AND thread_id = ? AND saved_at >= ?',
        [videoId, threadId, Date.now() - RETENTION_MS]);
      try {
        return rows.goToFirstRow() ? JSON.parse(rows.getString(0)) as WatchCommentsPage : undefined;
      } finally {
        try {
          rows.close();
        } catch (_) {
        }
      }
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(0x0, 'CommentCache', 'read %{public}s/%{public}s failed: %{public}s',
        videoId, threadId, err.message ?? String(error));
      return undefined;
    }
  }

  async write(videoId: string, threadId: string, page: WatchCommentsPage): Promise<void> {
    try {
      const db = await this.db;
      await db.executeSql('INSERT OR REPLACE INTO comment_pages (video_id, thread_id, saved_at, page) VALUES (?, ?, ?, ?)',
        [videoId, threadId, Date.now(), JSON.stringify(page)]);
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(0x0, 'CommentCache', 'write %{public}s/%{public}s failed: %{public}s',
        videoId, threadId, err.message ?? String(error));
    }
  }
}
