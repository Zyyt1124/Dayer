/**
 * coach_feedback 表的唯一权威定义。建表与查询都从这里取列名，避免两边字符串写岔。
 * 单独成文件是为了让 Migration 与 CoachFeedbackDao 都能引用而不产生循环依赖。
 *
 * ⚠️ 与 TimeUtil / TaskFlow / Migration / TaskSchema 同一条铁律：本文件**禁止 import 任何 @kit 模块**。
 * Migration.ets 要 import 这里的建表语句，而 Migration.ets 被 entry/src/test/ 的本地单测直接 import
 * —— 这里一旦沾上 @kit，那批单测会**在编译期**整个垮掉（不是运行期某条用例失败，是整个套件跑不起来）。
 *
 * ⚠️ 本表的 DDL **必须**是 `CREATE TABLE IF NOT EXISTS`：Migration.test.ets 有一条
 * `every_step_is_itself_idempotent_sql`，会遍历**每一步** SQL 断言它含 `IF NOT EXISTS`。
 * 这正是本工程宁可「新增一张表」也**绝不用 `ALTER TABLE ... ADD COLUMN`** 的原因 ——
 * 加列没有 `IF NOT EXISTS` 语法，一旦撞上「语句执行成功、但版本号回写失败」，下次启动整段重跑
 * 就会 duplicate column 抛错，**数据库从此打不开**，App 永久起不来。
 */

export const TABLE_COACH_FEEDBACK: string = 'coach_feedback';

export class CoachFeedbackCol {
  static readonly TASK_ID: string = 'task_id';
  static readonly CATEGORY_ID: string = 'category_id';
  static readonly SUGGESTED_MINUTES: string = 'suggested_minutes';
  static readonly CHOSEN_MINUTES: string = 'chosen_minutes';
  static readonly OUTCOME: string = 'outcome';
  static readonly CREATE_TIME: string = 'create_time';
}

/**
 * `task_id` 直接做主键，不另立自增 id 列。
 *
 * 于是「一个任务最多一行表态」由**数据库结构性保证**，而不是靠页面里「先删再插」的纪律去维持；
 * 写入也随之塌缩成一条 `ON_CONFLICT_REPLACE`（见 CoachFeedbackDao），没有「删成功、插失败」的丢行窗口。
 *
 * 顺带白拿一条性质：`task` 表用的是 INTEGER PRIMARY KEY AUTOINCREMENT，主键**永不回收**，
 * 所以任务被删后遗留的那行反馈，其 task_id 不会被新任务复用，不存在张冠李戴。
 * （本工程刻意**不做**级联删除：那是一次真实表态，仍该计入历史。）
 *
 * ⚠️ 列一律 NOT NULL 且带默认值，与 task 表那 4 个可空时间列**不同**：那里可空是因为
 * 「未设置」是个真实状态，而这里的每一列在写入时都必然有值。
 */
export const CREATE_COACH_FEEDBACK_SQL: string =
  `CREATE TABLE IF NOT EXISTS ${TABLE_COACH_FEEDBACK} (` +
    `${CoachFeedbackCol.TASK_ID} INTEGER PRIMARY KEY, ` +
    `${CoachFeedbackCol.CATEGORY_ID} INTEGER NOT NULL DEFAULT 0, ` +
    `${CoachFeedbackCol.SUGGESTED_MINUTES} INTEGER NOT NULL DEFAULT 0, ` +
    `${CoachFeedbackCol.CHOSEN_MINUTES} INTEGER NOT NULL DEFAULT 0, ` +
    `${CoachFeedbackCol.OUTCOME} INTEGER NOT NULL DEFAULT 0, ` +
    `${CoachFeedbackCol.CREATE_TIME} INTEGER NOT NULL DEFAULT 0` +
  `)`;
