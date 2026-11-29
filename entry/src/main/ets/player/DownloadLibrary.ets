import { common } from '@kit.AbilityKit';
import { relationalStore } from '@kit.ArkData';
import { fileIo as fs } from '@kit.CoreFileKit';

export interface DownloadedVideo {
  id: string;
  title: string;
  channel: string;
  duration: number;
  path: string;
}

export class DownloadLibrary {
  readonly folder: string;
  private context: common.UIAbilityContext;

  constructor(context: common.UIAbilityContext) {
    this.context = context;
    this.folder = context.filesDir + '/downloads';
  }

  private async open(): Promise<relationalStore.RdbStore> {
    const db = await relationalStore.getRdbStore(this.context, {
      name: 'downloads.db', securityLevel: relationalStore.SecurityLevel.S1
    });
    await db.executeSql('CREATE TABLE IF NOT EXISTS downloads (' +
      'video_id TEXT PRIMARY KEY, title TEXT NOT NULL, channel TEXT NOT NULL, duration REAL NOT NULL, saved_at INTEGER NOT NULL)');
    return db;
  }

  async save(tempPath: string, id: string, title: string, channel: string, duration: number): Promise<void> {
    const db = await this.open();
    await fs.rename(tempPath, this.folder + '/' + id + '.mp4');
    await db.executeSql('INSERT OR REPLACE INTO downloads (video_id, title, channel, duration, saved_at) VALUES (?, ?, ?, ?, ?)',
      [id, title, channel, duration, Date.now()]);
  }

  async list(): Promise<DownloadedVideo[]> {
    const db = await this.open();
    const records: DownloadedVideo[] = [];
    const rows = await db.querySql('SELECT video_id, title, channel, duration FROM downloads ORDER BY saved_at DESC');
    try {
      while (rows.goToNextRow()) {
        const id = rows.getString(0);
        records.push({
          id, title: rows.getString(1), channel: rows.getString(2), duration: rows.getDouble(3),
          path: this.folder + '/' + id + '.mp4'
        });
      }
    } finally {
      rows.close();
    }
    const available: DownloadedVideo[] = [];
    for (const record of records) {
      if (await fs.access(record.path).catch(() => false)) {
        available.push(record);
      }
    }
    return available;
  }

  async remove(id: string): Promise<void> {
    const db = await this.open();
    await fs.unlink(this.folder + '/' + id + '.mp4').catch(() => {});
    await db.executeSql('DELETE FROM downloads WHERE video_id = ?', [id]);
  }
}
