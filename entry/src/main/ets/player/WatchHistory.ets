import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';

export interface WatchedVideo {
  id: string;
  title: string;
  channel: string;
  position: number;
  duration: number;
  watchedAt: number;
}

const HISTORY_LIMIT = 200;

export class WatchHistory {
  private db: Promise<relationalStore.RdbStore>;

  constructor(context: common.UIAbilityContext) {
    this.db = this.open(context);
  }

  private async open(context: common.UIAbilityContext): Promise<relationalStore.RdbStore> {
    const db = await relationalStore.getRdbStore(context, {
      name: 'watch_history.db',
      securityLevel: relationalStore.SecurityLevel.S1
    });
    await db.executeSql('CREATE TABLE IF NOT EXISTS history (' +
      'video_id TEXT PRIMARY KEY, title TEXT NOT NULL, channel TEXT NOT NULL, ' +
      'position REAL NOT NULL, duration REAL NOT NULL, watched_at INTEGER NOT NULL)');
    return db;
  }

  async record(id: string, title: string, channel: string, position: number, duration: number): Promise<void> {
    if (!id || !title || !Number.isFinite(position) || !Number.isFinite(duration) || duration <= 0) {
      return;
    }
    const db = await this.db;
    await db.executeSql('INSERT OR REPLACE INTO history ' +
      '(video_id, title, channel, position, duration, watched_at) VALUES (?, ?, ?, ?, ?, ?)',
      [id, title, channel || '', Math.max(0, position), duration, Date.now()]);
    await db.executeSql('DELETE FROM history WHERE video_id NOT IN ' +
      '(SELECT video_id FROM history ORDER BY watched_at DESC LIMIT ?)', [HISTORY_LIMIT]);
  }

  async list(): Promise<WatchedVideo[]> {
    const db = await this.db;
    const records: WatchedVideo[] = [];
    const rows = await db.querySql('SELECT video_id, title, channel, position, duration, watched_at ' +
      'FROM history ORDER BY watched_at DESC LIMIT ?', [HISTORY_LIMIT]);
    try {
      while (rows.goToNextRow()) {
        records.push({
          id: rows.getString(0),
          title: rows.getString(1),
          channel: rows.getString(2),
          position: rows.getDouble(3),
          duration: rows.getDouble(4),
          watchedAt: rows.getLong(5)
        });
      }
    } finally {
      rows.close();
    }
    return records;
  }

  async remove(id: string): Promise<void> {
    const db = await this.db;
    await db.executeSql('DELETE FROM history WHERE video_id = ?', [id]);
  }
}
