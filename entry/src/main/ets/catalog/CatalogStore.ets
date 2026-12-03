import { common } from '@kit.AbilityKit';
import { relationalStore as rdb } from '@kit.ArkData';
import { Video } from './Models';

const MAX_AGE_MS = 30 * 24 * 60 * 60 * 1000;

export class CatalogStore {
  private db: rdb.RdbStore;

  private constructor(db: rdb.RdbStore) {
    this.db = db;
  }

  static async open(context: common.UIAbilityContext, fixture: boolean): Promise<CatalogStore> {
    const db = await rdb.getRdbStore(context, {
      name: fixture ? 'video_catalog_fixture.db' : 'video_catalog.db',
      securityLevel: rdb.SecurityLevel.S1
    });
    await db.executeSql('CREATE TABLE IF NOT EXISTS videos (id TEXT PRIMARY KEY, title TEXT NOT NULL, ' +
      'channel TEXT NOT NULL, thumbnail TEXT NOT NULL, duration TEXT NOT NULL, kids INTEGER NOT NULL, saved INTEGER NOT NULL)');
    await db.executeSql('CREATE TABLE IF NOT EXISTS searches (term TEXT PRIMARY KEY, saved INTEGER NOT NULL)');
    await db.executeSql('CREATE TABLE IF NOT EXISTS matches (term TEXT NOT NULL, position INTEGER NOT NULL, ' +
      'id TEXT NOT NULL, PRIMARY KEY (term, position))');
    await db.executeSql('CREATE TABLE IF NOT EXISTS favorites (id TEXT PRIMARY KEY, saved INTEGER NOT NULL)');
    const store = new CatalogStore(db);
    await store.expire();
    return store;
  }

  private async expire(): Promise<void> {
    const cutoff = Date.now() - MAX_AGE_MS;
    const tx = await this.db.createTransaction();
    try {
      await tx.execute('DELETE FROM matches WHERE term IN (SELECT term FROM searches WHERE saved <= ?)', [cutoff]);
      await tx.execute('DELETE FROM searches WHERE saved <= ?', [cutoff]);
      await tx.execute('DELETE FROM videos WHERE saved <= ?', [cutoff]);
      await tx.commit();
    } catch (_) {
      await tx.rollback();
      throw new Error('无法清理过期缓存');
    }
  }

  async searchAge(term: string): Promise<number | undefined> {
    const rs = await this.db.querySql('SELECT saved FROM searches WHERE term = ? AND saved > ?',
      [term, Date.now() - MAX_AGE_MS]);
    try {
      return rs.goToFirstRow() ? Date.now() - rs.getLong(0) : undefined;
    } finally {
      rs.close();
    }
  }

  async searchResults(term: string): Promise<Video[]> {
    return this.read('SELECT v.* FROM matches m JOIN videos v ON m.id = v.id ' +
      'WHERE m.term = ? AND v.saved > ? ORDER BY m.position', [term, Date.now() - MAX_AGE_MS]);
  }

  private async read(sql: string, args: rdb.ValueType[]): Promise<Video[]> {
    const rs = await this.db.querySql(sql, args);
    const videos: Video[] = [];
    try {
      while (rs.goToNextRow()) {
        videos.push({
          id: rs.getString(0),
          title: rs.getString(1),
          channel: rs.getString(2),
          thumbnail: rs.getString(3),
          duration: rs.getString(4),
          kids: rs.getLong(5) !== 0
        });
      }
    } finally {
      rs.close();
    }
    return videos;
  }

  async updateSearch(term: string, videos: Video[]): Promise<void> {
    const now = Date.now();
    const tx = await this.db.createTransaction();
    try {
      await tx.execute('INSERT OR REPLACE INTO searches (term, saved) VALUES (?, ?)', [term, now]);
      await tx.execute('DELETE FROM matches WHERE term = ?', [term]);
      for (let i = 0; i < videos.length; i++) {
        const video = videos[i];
        await this.writeVideo(tx, video, now);
        await tx.execute('INSERT INTO matches (term, position, id) VALUES (?, ?, ?)', [term, i, video.id]);
      }
      await tx.commit();
    } catch (_) {
      await tx.rollback();
      throw new Error('无法保存搜索结果');
    }
  }

  async updateVideos(videos: Video[]): Promise<void> {
    const tx = await this.db.createTransaction();
    try {
      const now = Date.now();
      for (const video of videos) {
        await this.writeVideo(tx, video, now);
      }
      await tx.commit();
    } catch (_) {
      await tx.rollback();
      throw new Error('无法刷新收藏信息');
    }
  }

  private async writeVideo(tx: rdb.Transaction, video: Video, now: number): Promise<void> {
    await tx.execute('INSERT OR REPLACE INTO videos (id, title, channel, thumbnail, duration, kids, saved) ' +
      'VALUES (?, ?, ?, ?, ?, ?, ?)',
      [video.id, video.title, video.channel, video.thumbnail, video.duration, video.kids ? 1 : 0, now]);
  }

  async favorite(videoId: string, add: boolean): Promise<void> {
    if (add) {
      await this.db.executeSql('INSERT OR IGNORE INTO favorites (id, saved) VALUES (?, ?)', [videoId, Date.now()]);
    } else {
      await this.db.executeSql('DELETE FROM favorites WHERE id = ?', [videoId]);
    }
  }

  async favorites(): Promise<Video[]> {
    return this.read("SELECT f.id, COALESCE(v.title, '视频'), COALESCE(v.channel, f.id), " +
      "COALESCE(v.thumbnail, ''), COALESCE(v.duration, ''), COALESCE(v.kids, 1) FROM favorites f " +
      'LEFT JOIN videos v ON f.id = v.id AND v.saved > ? ORDER BY f.saved DESC', [Date.now() - MAX_AGE_MS]);
  }

  async favoritesToRefresh(): Promise<string[]> {
    const rs = await this.db.querySql('SELECT f.id FROM favorites f LEFT JOIN videos v ON f.id = v.id ' +
      'WHERE v.saved IS NULL OR v.saved < ? ORDER BY f.saved DESC LIMIT 50', [Date.now() - MAX_AGE_MS + 86400000]);
    const ids: string[] = [];
    try {
      while (rs.goToNextRow()) {
        ids.push(rs.getString(0));
      }
    } finally {
      rs.close();
    }
    return ids;
  }
}
