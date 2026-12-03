import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { relationalStore } from '@kit.ArkData';
import { BrowseSnapshot } from './NativeBrowseData';
import { hilog } from '../utils/AppHilog';
import { HomeSnapshot } from './HomeSnapshot';

const RETENTION = 7 * 24 * 60 * 60 * 1000;

export class HomeCache {
  private db: Promise<relationalStore.RdbStore>;

  constructor(context: common.UIAbilityContext) {
    this.db = this.open(context);
  }

  private async open(context: common.UIAbilityContext): Promise<relationalStore.RdbStore> {
    try {
      const store = await relationalStore.getRdbStore(context, {
        name: 'home_feed.db',
        securityLevel: relationalStore.SecurityLevel.S1
      });
      await store.executeSql('CREATE TABLE IF NOT EXISTS home_snapshots (' +
        'category TEXT PRIMARY KEY, saved_at INTEGER NOT NULL, snapshot TEXT NOT NULL)');
      await store.executeSql('DELETE FROM home_snapshots WHERE saved_at < ?', [Date.now() - RETENTION]);
      return store;
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(0x0, 'HomeCache', 'open db failed: %{public}s', err.message ?? String(error));
      throw new Error(err.message ?? String(error));
    }
  }

  async read(category: string): Promise<HomeSnapshot | undefined> {
    try {
      const db = await this.db;
      const rows = await db.querySql('SELECT snapshot FROM home_snapshots WHERE category = ? AND saved_at >= ?',
        [category, Date.now() - RETENTION]);
      try {
        return rows.goToFirstRow() ? JSON.parse(rows.getString(0)) as HomeSnapshot : undefined;
      } finally {
        try {
          rows.close();
        } catch (_) {
        }
      }
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(0x0, 'HomeCache', 'read %{public}s failed: %{public}s', category, err.message ?? String(error));
      return undefined;
    }
  }

  async readBrowse(path: string): Promise<BrowseSnapshot | undefined> {
    try {
      const db = await this.db;
      const rows = await db.querySql('SELECT snapshot FROM home_snapshots WHERE category = ? AND saved_at >= ?',
        ['browse:' + path, Date.now() - RETENTION]);
      try {
        return rows.goToFirstRow() ? JSON.parse(rows.getString(0)) as BrowseSnapshot : undefined;
      } finally {
        try {
          rows.close();
        } catch (_) {
        }
      }
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(0x0, 'HomeCache', 'read browse %{public}s failed: %{public}s', path, err.message ?? String(error));
      return undefined;
    }
  }

  async replaceBrowse(path: string, snapshot: BrowseSnapshot): Promise<void> {
    try {
      const db = await this.db;
      await db.executeSql('INSERT OR REPLACE INTO home_snapshots (category, saved_at, snapshot) VALUES (?, ?, ?)',
        ['browse:' + path, Date.now(), JSON.stringify(snapshot)]);
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(0x0, 'HomeCache', 'replace browse %{public}s failed: %{public}s', path, err.message ?? String(error));
    }
  }

  async removeBrowse(path: string): Promise<void> {
    try {
      const db = await this.db;
      await db.executeSql('DELETE FROM home_snapshots WHERE category = ?', ['browse:' + path]);
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(0x0, 'HomeCache', 'remove browse %{public}s failed: %{public}s', path, err.message ?? String(error));
    }
  }

  async replace(category: string, snapshot: HomeSnapshot): Promise<void> {
    try {
      const db = await this.db;
      await db.executeSql('INSERT OR REPLACE INTO home_snapshots (category, saved_at, snapshot) VALUES (?, ?, ?)',
        [category, Date.now(), JSON.stringify(snapshot)]);
    } catch (error) {
      const err = error as BusinessError;
      hilog.warn(0x0, 'HomeCache', 'replace %{public}s failed: %{public}s', category, err.message ?? String(error));
    }
  }
}
