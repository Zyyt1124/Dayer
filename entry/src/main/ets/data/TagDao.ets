import { relationalStore } from '@kit.ArkData';
import { BusinessError } from '@kit.BasicServicesKit';
import { Logger } from '../common/Logger';
import { Tag } from '../model/Tag';
import { DbHelper } from './DbHelper';
import { TABLE_TAG, TABLE_TASK_TAG, TagCol, TaskTagCol } from './TagSchema';

const TAG: string = 'TagDao';

/**
 * 标签与任务-标签绑定的持久化访问。
 *
 * 每次写操作仍是「单行操作不用事务」：删除一个自定义标签拆成删绑定、删标签两行，
 * 中途失败最坏留下没有任何绑定的孤立绑定行（不会显示，也不会误删别的），
 * 下次删除同名时会连同清掉，属于可接受的两行窗口。
 */
export class TagDao {

  /** 全部标签：内置在前（id 1–5），自定义在后 */
  static async listTags(): Promise<Tag[]> {
    const tags: Tag[] = [];
    let rs: relationalStore.ResultSet | null = null;
    try {
      const store: relationalStore.RdbStore = await DbHelper.getStore();
      rs = await store.querySql(
        `SELECT ${TagCol.ID}, ${TagCol.NAME}, ${TagCol.BUILTIN} FROM ${TABLE_TAG} ` +
        `ORDER BY ${TagCol.BUILTIN} DESC, ${TagCol.ID} ASC`, []);
      while (rs.goToNextRow()) {
        const tag: Tag = new Tag();
        tag.id = rs.getLong(rs.getColumnIndex(TagCol.ID));
        tag.name = rs.getString(rs.getColumnIndex(TagCol.NAME));
        tag.builtin = rs.getLong(rs.getColumnIndex(TagCol.BUILTIN)) !== 0;
        tags.push(tag);
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `listTags failed: ${e.code} ${e.message}`);
      throw e as Error;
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
    return tags;
  }

  /** 新建自定义标签，返回新 id；失败上抛（名字唯一冲突也走这里，由调用方提示） */
  static async addTag(name: string): Promise<number> {
    try {
      const store: relationalStore.RdbStore = await DbHelper.getStore();
      const bucket: relationalStore.ValuesBucket = {};
      bucket[TagCol.NAME] = name;
      bucket[TagCol.BUILTIN] = 0;
      const rowId: number = await store.insert(TABLE_TAG, bucket);
      Logger.info(TAG, `add tag id=${rowId} name=${name}`);
      return rowId;
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `addTag failed: ${e.code} ${e.message}`);
      throw e as Error;
    }
  }

  /** 重命名自定义标签（内置标签不可改名：谓词里带 builtin = 0） */
  static async renameTag(id: number, name: string): Promise<number> {
    try {
      const store: relationalStore.RdbStore = await DbHelper.getStore();
      const bucket: relationalStore.ValuesBucket = {};
      bucket[TagCol.NAME] = name;
      const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_TAG);
      predicates.equalTo(TagCol.ID, id);
      predicates.and();
      predicates.equalTo(TagCol.BUILTIN, 0);
      return await store.update(bucket, predicates);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `renameTag failed: ${e.code} ${e.message}`);
      throw e as Error;
    }
  }

  /** 删除自定义标签及其全部绑定（内置标签删不掉：谓词带 builtin = 0） */
  static async deleteTag(id: number): Promise<void> {
    try {
      const store: relationalStore.RdbStore = await DbHelper.getStore();
      const bindPred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_TASK_TAG);
      bindPred.equalTo(TaskTagCol.TAG_ID, id);
      await store.delete(bindPred);
      const tagPred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_TAG);
      tagPred.equalTo(TagCol.ID, id);
      tagPred.and();
      tagPred.equalTo(TagCol.BUILTIN, 0);
      await store.delete(tagPred);
      Logger.info(TAG, `delete tag id=${id}`);
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `deleteTag failed: ${e.code} ${e.message}`);
      throw e as Error;
    }
  }

  /** 某个任务绑定的全部标签 id（升序） */
  static async getTaskTagIds(taskId: number): Promise<number[]> {
    const ids: number[] = [];
    let rs: relationalStore.ResultSet | null = null;
    try {
      const store: relationalStore.RdbStore = await DbHelper.getStore();
      rs = await store.querySql(
        `SELECT ${TaskTagCol.TAG_ID} FROM ${TABLE_TASK_TAG} WHERE ${TaskTagCol.TASK_ID} = ? ` +
        `ORDER BY ${TaskTagCol.TAG_ID} ASC`, [taskId]);
      while (rs.goToNextRow()) {
        ids.push(rs.getLong(rs.getColumnIndex(TaskTagCol.TAG_ID)));
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `getTaskTagIds failed: ${e.code} ${e.message}`);
      throw e as Error;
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
    return ids;
  }

  /** 覆盖一个任务的全部标签绑定 */
  static async setTaskTagIds(taskId: number, ids: number[]): Promise<void> {
    try {
      const store: relationalStore.RdbStore = await DbHelper.getStore();
      const pred: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_TASK_TAG);
      pred.equalTo(TaskTagCol.TASK_ID, taskId);
      await store.delete(pred);
      for (const tagId of ids) {
        const bucket: relationalStore.ValuesBucket = {};
        bucket[TaskTagCol.TASK_ID] = taskId;
        bucket[TaskTagCol.TAG_ID] = tagId;
        await store.insert(TABLE_TASK_TAG, bucket,
          relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `setTaskTagIds failed: ${e.code} ${e.message}`);
      throw e as Error;
    }
  }

  /** 给一批任务追加同一个标签（已绑定的重复插入被 REPLACE 吞掉，幂等） */
  static async addTagToTasks(taskIds: number[], tagId: number): Promise<void> {
    try {
      const store: relationalStore.RdbStore = await DbHelper.getStore();
      for (const taskId of taskIds) {
        const bucket: relationalStore.ValuesBucket = {};
        bucket[TaskTagCol.TASK_ID] = taskId;
        bucket[TaskTagCol.TAG_ID] = tagId;
        await store.insert(TABLE_TASK_TAG, bucket,
          relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
      }
    } catch (err) {
      const e: BusinessError = err as BusinessError;
      Logger.error(TAG, `addTagToTasks failed: ${e.code} ${e.message}`);
      throw e as Error;
    }
  }

  /** 复制一个任务的标签绑定到另一个任务 */
  static async copyTaskTags(fromTaskId: number, toTaskId: number): Promise<void> {
    const ids: number[] = await TagDao.getTaskTagIds(fromTaskId);
    if (ids.length > 0) {
      await TagDao.setTaskTagIds(toTaskId, ids);
    }
  }
}
