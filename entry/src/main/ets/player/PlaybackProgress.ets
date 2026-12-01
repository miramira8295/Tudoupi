import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { relationalStore } from '@kit.ArkData';
import { hilog } from '../utils/AppHilog';

function resumable(seconds: number, duration: number): boolean {
  return seconds >= 10 && duration > 0 && duration - seconds > 10 && seconds / duration < 0.95;
}

export class PlaybackProgress {
  private db: Promise<relationalStore.RdbStore>;

  constructor(context: common.UIAbilityContext) {
    this.db = this.open(context);
  }

  private async open(context: common.UIAbilityContext): Promise<relationalStore.RdbStore> {
    try {
      const db = await relationalStore.getRdbStore(context, {
        name: 'playback_progress.db',
        securityLevel: relationalStore.SecurityLevel.S1
      });
      await db.executeSql('CREATE TABLE IF NOT EXISTS checkpoints (' +
        'video_id TEXT PRIMARY KEY, position REAL NOT NULL, duration REAL NOT NULL)');
      return db;
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(0x0, 'PlaybackProgress', 'open db failed: %{public}s', err.message ?? String(error));
      throw new Error(err.message ?? String(error));
    }
  }

  async read(id: string): Promise<number> {
    try {
      const db = await this.db;
      const rows = await db.querySql('SELECT position, duration FROM checkpoints WHERE video_id = ?', [id]);
      try {
        if (rows.goToFirstRow()) {
          const position = rows.getDouble(0);
          return resumable(position, rows.getDouble(1)) ? position : 0;
        }
        return 0;
      } finally {
        try {
          rows.close();
        } catch (_) {
        }
      }
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(0x0, 'PlaybackProgress', 'read %{public}s failed: %{public}s', id, err.message ?? String(error));
      return 0;
    }
  }

  async save(id: string, seconds: number, duration: number): Promise<void> {
    if (!Number.isFinite(seconds) || !Number.isFinite(duration) || duration <= 0) {
      return;
    }
    try {
      const db = await this.db;
      if (resumable(seconds, duration)) {
        await db.executeSql('INSERT OR REPLACE INTO checkpoints (video_id, position, duration) VALUES (?, ?, ?)',
          [id, seconds, duration]);
      } else {
        await db.executeSql('DELETE FROM checkpoints WHERE video_id = ?', [id]);
      }
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(0x0, 'PlaybackProgress', 'save %{public}s failed: %{public}s', id, err.message ?? String(error));
    }
  }
}
