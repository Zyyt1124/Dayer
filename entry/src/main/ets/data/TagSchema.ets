/**
 * 自定义标签表与「任务-标签」绑定表的唯一权威定义。
 *
 * 内置五大分类（工作/学习/生活/娱乐/健身）也作为 tag 表里的 1–5 号行存在，
 * 这样多标签绑定对内置与自定义一视同仁；task 表原来的 category_id 继续保留，
 * 始终等于「所选内置标签里 id 最小的那个 − 1」，统计页/参考倍率这些按分类算的逻辑不用改。
 *
 * ⚠️ 禁止 import 任何 @kit 模块（Migration 被本地单测 import）。
 */
export const TABLE_TAG: string = 'tag';
export const TABLE_TASK_TAG: string = 'task_tag';

export class TagCol {
  static readonly ID: string = 'id';
  static readonly NAME: string = 'name';
  static readonly BUILTIN: string = 'builtin';
}

export class TaskTagCol {
  static readonly TASK_ID: string = 'task_id';
  static readonly TAG_ID: string = 'tag_id';
}

export const CREATE_TAG_SQL: string =
  `CREATE TABLE IF NOT EXISTS ${TABLE_TAG} (` +
    `${TagCol.ID} INTEGER PRIMARY KEY AUTOINCREMENT, ` +
    `${TagCol.NAME} TEXT NOT NULL UNIQUE, ` +
    `${TagCol.BUILTIN} INTEGER NOT NULL DEFAULT 0` +
  `)`;

export const CREATE_TASK_TAG_SQL: string =
  `CREATE TABLE IF NOT EXISTS ${TABLE_TASK_TAG} (` +
    `${TaskTagCol.TASK_ID} INTEGER NOT NULL, ` +
    `${TaskTagCol.TAG_ID} INTEGER NOT NULL, ` +
    `PRIMARY KEY (${TaskTagCol.TASK_ID}, ${TaskTagCol.TAG_ID})` +
  `)`;

/**
 * 内置五个标签。id 必须保持 1–5：task.category_id = 内置标签 id − 1 这个映射写死在 DAO 里。
 * 名字只在「内置标签被改名前」用于展示兜底，界面实际显示仍走 categoryText 资源。
 * INSERT OR IGNORE 与 CREATE TABLE IF NOT EXISTS 同样幂等，可安全重跑。
 */
export const SEED_BUILTIN_TAGS_SQL: string =
  `INSERT OR IGNORE INTO ${TABLE_TAG} (${TagCol.ID}, ${TagCol.NAME}, ${TagCol.BUILTIN}) VALUES ` +
  `(1, '工作', 1), (2, '学习', 1), (3, '生活', 1), (4, '娱乐', 1), (5, '健身', 1)`;
