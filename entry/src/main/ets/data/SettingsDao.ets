import { relationalStore } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { Logger } from '../common/Logger';
import { DbHelper } from './DbHelper';
import { SettingCol, TABLE_SETTING } from './SettingsSchema';

const TAG: string = 'SettingsDao';

/** 一条待写入的设置 */
export class SettingPair {
  key: string;
  value: string;

  constructor(key: string, value: string) {
    this.key = key;
    this.value = value;
  }
}

/**
 * 键值设置的持久化访问。
 * 与其余 DAO 一样：每个操作完整 try/catch，记日志后原样上抛，不吞异常。
 */
export class SettingsDao {

  /** 读一个键；不存在或查询失败都返回空串（设置项缺失就按默认值处理，不该拦住页面） */
  static async get(key: string): Promise<string> {
    let rs: relationalStore.ResultSet | null = null;
    try {
      const store: relationalStore.RdbStore = await DbHelper.getStore();
      rs = await store.querySql(
        `SELECT ${SettingCol.VALUE} FROM ${TABLE_SETTING} WHERE ${SettingCol.KEY} = ?`, [key]);
      if (rs.goToFirstRow()) {
        return rs.getString(rs.getColumnIndex(SettingCol.VALUE));
      }
      return '';
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `get setting ${key} failed: ${e.code} ${e.message}`);
      return '';
    } finally {
      if (rs !== null) {
        try {
          rs.close();
        } catch (err) {
          const e: BusinessError = err as BusinessError;
          Logger.warn(TAG, `close resultSet failed: ${e.code} ${e.message}`);
        }
      }
    }
  }

  /** 写一个键（存在则覆盖） */
  static async set(key: string, value: string): Promise<void> {
    try {
      const store: relationalStore.RdbStore = await DbHelper.getStore();
      const bucket: relationalStore.ValuesBucket = {};
      bucket[SettingCol.KEY] = key;
      bucket[SettingCol.VALUE] = value;
      const rowId: number = await store.insert(TABLE_SETTING, bucket,
        relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
      if (rowId === -1) {
        Logger.warn(TAG, `set setting ${key} returned -1`);
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `set setting ${key} failed: ${e.code} ${e.message}`);
      throw e as Error;
    }
  }

  /** 顺序读多个键（缺省为空串）。草稿恢复要读十来个键，逐个 then 太啰嗦 */
  static async getMany(keys: string[]): Promise<string[]> {
    const out: string[] = [];
    for (const key of keys) {
      out.push(await SettingsDao.get(key));
    }
    return out;
  }

  /** 顺序写多条设置（草稿保存与清除用） */
  static async setMany(pairs: SettingPair[]): Promise<void> {
    for (const pair of pairs) {
      await SettingsDao.set(pair.key, pair.value);
    }
  }

  /** 删除一个键（恢复默认） */
  static async remove(key: string): Promise<void> {
    try {
      const store: relationalStore.RdbStore = await DbHelper.getStore();
      const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_SETTING);
      predicates.equalTo(SettingCol.KEY, key);
      await store.delete(predicates);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `remove setting ${key} failed: ${e.code} ${e.message}`);
      throw e as Error;
    }
  }
}
