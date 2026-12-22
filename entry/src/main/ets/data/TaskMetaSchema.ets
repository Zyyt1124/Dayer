/**
 * 任务扩展字段表的唯一权威定义。
 *
 * 为什么单独一张表而不是给 task 加列：本工程「迁移每一步都必须自身幂等」，
 * 而 SQLite 的 `ALTER TABLE ... ADD COLUMN` 没有 `IF NOT EXISTS`，见 Migration.ets 的头注释。
 * 一张 task_id 作主键的扩展表可以带 `IF NOT EXISTS` 建出来，老任务没有对应行时
 * 用 COALESCE 读默认值，等价于「全部默认」。
 *
 * ⚠️ 与其余 Schema 文件同一条铁律：**禁止 import 任何 @kit 模块**（Migration 被本地单测 import）。
 */
export const TABLE_TASK_META: string = 'task_meta';

export class TaskMetaCol {
  static readonly TASK_ID: string = 'task_id';
  static readonly BUFFER_MINUTES: string = 'buffer_minutes';
  static readonly PINNED: string = 'pinned';
  static readonly STARRED: string = 'starred';
  static readonly ARCHIVED: string = 'archived';
  static readonly REPEAT_RULE: string = 'repeat_rule';
  static readonly REPEAT_END: string = 'repeat_end';
  static readonly PROCRASTINATE_MINUTES: string = 'procrastinate_minutes';
  static readonly PROCRASTINATE_REASON: string = 'procrastinate_reason';
  static readonly SORT_ORDER: string = 'sort_order';
}

/**
 * repeat_rule：0 不重复 / 1 每天 / 2 每周 / 3 每月（与 model/Task.ets 的 RepeatRule 对应）。
 * repeat_end 可空：NULL = 永久重复。
 */
export const CREATE_TASK_META_SQL: string =
  `CREATE TABLE IF NOT EXISTS ${TABLE_TASK_META} (` +
    `${TaskMetaCol.TASK_ID} INTEGER PRIMARY KEY, ` +
    `${TaskMetaCol.BUFFER_MINUTES} INTEGER NOT NULL DEFAULT 0, ` +
    `${TaskMetaCol.PINNED} INTEGER NOT NULL DEFAULT 0, ` +
    `${TaskMetaCol.STARRED} INTEGER NOT NULL DEFAULT 0, ` +
    `${TaskMetaCol.ARCHIVED} INTEGER NOT NULL DEFAULT 0, ` +
    `${TaskMetaCol.REPEAT_RULE} INTEGER NOT NULL DEFAULT 0, ` +
    `${TaskMetaCol.REPEAT_END} INTEGER, ` +
    `${TaskMetaCol.PROCRASTINATE_MINUTES} INTEGER NOT NULL DEFAULT 0, ` +
    `${TaskMetaCol.PROCRASTINATE_REASON} TEXT NOT NULL DEFAULT '', ` +
    `${TaskMetaCol.SORT_ORDER} INTEGER NOT NULL DEFAULT 0` +
  `)`;
