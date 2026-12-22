import { CREATE_COACH_FEEDBACK_SQL } from './CoachFeedbackSchema';
import { CREATE_SETTING_SQL } from './SettingsSchema';
import { CREATE_TAG_SQL, CREATE_TASK_TAG_SQL, SEED_BUILTIN_TAGS_SQL } from './TagSchema';
import { CREATE_TASK_META_SQL } from './TaskMetaSchema';
import { CREATE_TASK_TABLE_SQL } from './TaskSchema';

/**
 * 数据库表结构的版本管理。
 *
 * ⚠️ 与 TimeUtil / TaskFlow 一样，本文件**禁止 import 任何 @kit 模块** ——
 * 「当前是第几版」「从某一版升到另一版该跑哪几条语句」都是纯逻辑，
 * 要能被 entry/src/test/ 的本地单测直接覆盖。真正执行 SQL 的只有 DbHelper。
 *
 * 为什么需要它：relationalStore **没有**安卓 SQLiteOpenHelper 那样的 onUpgrade 回调。
 * 官方给的方案是自己读写 `RdbStore.version`（@since 10，已核对 .d.ts），再决定执行哪些语句。
 * 而且 `StoreConfig` 里**根本没有 version 字段**，版本号只能在开库之后写。
 *
 * 关键前提：本工程此前的代码**从没写过版本号**，所以已经装在机器上的库读出来是 0。
 * 因此版本 0 必须走「建立初始结构」那条路，否则老库会因为「无需迁移」而丢掉表结构。
 */

/** 当前表结构版本。**每次改动表结构都要 +1，并在下面 MIGRATIONS 里补一条对应语句。** */
export const DB_VERSION: number = 7;

/** 一条结构变更：把库升到 version 这个版本号时，需要执行的 SQL */
class MigrationStep {
  version: number;
  sql: string;

  constructor(version: number, sql: string) {
    this.version = version;
    this.sql = sql;
  }
}

/**
 * 全部结构变更，按 version 升序。
 *
 * 每条的 sql 都必须**自身幂等**（建表带 IF NOT EXISTS；加列前先判断列是否存在），
 * 因为迁移中途失败时下次启动会整段重跑。见 migrate() 的注释。
 */
const MIGRATIONS: MigrationStep[] = [
  // v1：初始结构，task 表
  new MigrationStep(1, CREATE_TASK_TABLE_SQL),
  // v2：建议反馈表（用户对「建议预留多久」的采纳 / 驳回表态）
  //
  // ⚠️ 这里是**建一张新表**，不是给 task 加一列 —— 这是刻意选的。SQLite 的
  // `ALTER TABLE ... ADD COLUMN` **没有 IF NOT EXISTS 语法**，加列必然违反上面那条
  // 「每步自身幂等」的约定；而更坏的是 DbHelper.migrate() 的写法会让它**永久锁死数据库**：
  // 语句执行成功、版本号回写失败时下次启动整段重跑 → duplicate column → 抛错 → 开不了库。
  // 建表带 IF NOT EXISTS，重跑天然安全。日后要给表加列，请沿用「新建表 + 数据搬迁」，
  // **不要**在这个数组里引入 ALTER。
  new MigrationStep(2, CREATE_COACH_FEEDBACK_SQL),
  // v3：任务扩展表（缓冲时间 / 置顶 / 星标 / 归档 / 重复 / 拖延记录 / 时间轴排序）
  new MigrationStep(3, CREATE_TASK_META_SQL),
  // v4：标签表（内置五个 + 自定义）
  new MigrationStep(4, CREATE_TAG_SQL),
  // v5：任务与标签的多对多绑定
  new MigrationStep(5, CREATE_TASK_TAG_SQL),
  // v6：键值设置表（主题 / 默认耗时 / 自动开始 / 自动归档 / 草稿 / 锁屏口令）
  new MigrationStep(6, CREATE_SETTING_SQL),
  // v7：内置五个标签的种子行（INSERT OR IGNORE 自身幂等）
  new MigrationStep(7, SEED_BUILTIN_TAGS_SQL)
];

/**
 * 从 from 版升到 to 版需要执行的 SQL。
 *
 * 三种边界情形是这里唯一容易写错的地方，逐条单测覆盖：
 * - `from === to`：空数组，已经是最新，一句都不跑；
 * - `from > to`：空数组。**降级不执行任何语句，调用方也不要回写版本号** ——
 *   用户装了旧版 App 覆盖新库时，宁可让它跑在「结构比预期新」的库上，
 *   也不能拿旧 SQL 去改坏数据；等装回新版自然恢复；
 * - `from <= 0`：视为「还没有任何结构」，会从版本 1 一路跑到当前版本（当前是建两张表）。
 *   新装的库和本工程此前没写过版本号的老库都落在这里。
 */
export function migrationSteps(from: number, to: number): string[] {
  if (from >= to) {
    return [];
  }
  const steps: string[] = [];
  for (const step of MIGRATIONS) {
    if (step.version > from && step.version <= to) {
      steps.push(step.sql);
    }
  }
  return steps;
}
