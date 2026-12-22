import { describe, it, expect } from '@ohos/hypium';
import { DB_VERSION, migrationSteps } from '../main/ets/data/Migration';

export default function migrationTest() {
  describe('Migration', () => {

    it('fresh_database_gets_the_initial_schema', 0, () => {
      // 全新库读出来是 0，「没写过版本号的老库」读出来同样是 0 ——
      // 两者走同一条路，所以这一个用例同时覆盖「新装」与「从无版本号升级」。
      // 断言「包含建表语句」而不是「长度为 1」：日后 DB_VERSION 涨到 2、3 时，
      // 从 0 升上来必然要连跑多步，写死长度会让这条测试变成每次加表都要改的噪音。
      const steps: string[] = migrationSteps(0, DB_VERSION);
      expect(steps.length > 0).assertTrue();
      let hasCreateTable: boolean = false;
      for (const sql of steps) {
        if (sql.indexOf('CREATE TABLE IF NOT EXISTS') >= 0) {
          hasCreateTable = true;
        }
      }
      expect(hasCreateTable).assertTrue();
    });

    it('up_to_date_database_runs_nothing', 0, () => {
      // 已经是最新版就一句都不跑，否则每次启动都在重复执行 DDL
      expect(migrationSteps(DB_VERSION, DB_VERSION).length).assertEqual(0);
    });

    it('downgrade_runs_nothing', 0, () => {
      // 装了旧版 App 覆盖新库：一条语句都不许执行 —— 旧 SQL 改新数据是单向的损坏
      expect(migrationSteps(DB_VERSION + 1, DB_VERSION).length).assertEqual(0);
      expect(migrationSteps(99, DB_VERSION).length).assertEqual(0);
    });

    it('non_positive_version_is_treated_as_no_schema', 0, () => {
      // 0 与负数都必须和「从 0 开始」走同一条路；-1 是防御性地覆盖「版本号读出异常值」
      expect(migrationSteps(-1, DB_VERSION).length)
        .assertEqual(migrationSteps(0, DB_VERSION).length);
    });

    it('repeated_calls_give_identical_steps', 0, () => {
      // 迁移中途失败后下次启动会整段重跑，同一个入参必须给出同样的结果
      const first: string[] = migrationSteps(0, DB_VERSION);
      const second: string[] = migrationSteps(0, DB_VERSION);
      expect(second.length).assertEqual(first.length);
      for (let i = 0; i < first.length; i++) {
        expect(second[i]).assertEqual(first[i]);
      }
    });

    it('every_step_is_itself_idempotent_sql', 0, () => {
      // 重跑安全的前提：每步 SQL 自身幂等。建表带 IF NOT EXISTS；
      // 唯一不是建表的一步是内置标签种子，用 INSERT OR IGNORE 同样可重跑。
      const steps: string[] = migrationSteps(0, DB_VERSION);
      for (const sql of steps) {
        const idempotent: boolean =
          sql.indexOf('IF NOT EXISTS') >= 0 || sql.indexOf('INSERT OR IGNORE') >= 0;
        expect(idempotent).assertTrue();
      }
    });

    it('fresh_database_gets_meta_tag_and_setting_tables', 0, () => {
      // DB v3–v7 的扩展表必须出现在从 0 升上来的路径里，老库升级同理
      const steps: string[] = migrationSteps(0, DB_VERSION);
      const joined: string = steps.join('\n');
      expect(joined.indexOf('task_meta') >= 0).assertTrue();
      expect(joined.indexOf('task_tag') >= 0).assertTrue();
      expect(joined.indexOf('dayer_setting') >= 0).assertTrue();
      expect(joined.indexOf('CREATE TABLE IF NOT EXISTS tag ') >= 0).assertTrue();
      expect(joined.indexOf('INSERT OR IGNORE INTO tag') >= 0).assertTrue();
    });

    it('v2_upgrades_to_exactly_the_extension_steps', 0, () => {
      // 已经装在机器上的 v2 老库升级不应重复建 task / coach_feedback
      const steps: string[] = migrationSteps(2, DB_VERSION);
      const joined: string = steps.join('\n');
      expect(joined.indexOf('task_meta') >= 0).assertTrue();
      expect(joined.indexOf('CREATE TABLE IF NOT EXISTS task ') === -1).assertTrue();
      expect(joined.indexOf('coach_feedback') === -1).assertTrue();
    });

    it('v1_upgrades_to_exactly_the_feedback_table', 0, () => {
      // 入参刻意用字面量 (1, 2) 而不是 (1, DB_VERSION)：这是「已装在机器上的 v1 老库」这条
      // 具体路径，它的结果不随 DB_VERSION 增长而变化，因此这条用例不会变成每次升版都要改的噪音。
      const steps: string[] = migrationSteps(1, 2);
      expect(steps.length).assertEqual(1);
      expect(steps[0].indexOf('CREATE TABLE IF NOT EXISTS') >= 0).assertTrue();
      expect(steps[0].indexOf('coach_feedback') >= 0).assertTrue();
      // 只有新表那一步。若建 task 表那句又冒出来，说明 v1 的步骤被重复执行了 ——
      // 那正是「迁移中途失败后整段重跑」时最危险的情形。
      expect(steps[0].indexOf('CREATE TABLE IF NOT EXISTS task ') === -1).assertTrue();
    });

    it('fresh_database_runs_both_table_steps', 0, () => {
      // 从 0 升上来必须两张表都建，否则新装用户的 coach_feedback 会缺表
      const steps: string[] = migrationSteps(0, 2);
      let taskTable: boolean = false;
      let feedbackTable: boolean = false;
      for (const sql of steps) {
        if (sql.indexOf('CREATE TABLE IF NOT EXISTS task ') >= 0) {
          taskTable = true;
        }
        if (sql.indexOf('coach_feedback') >= 0) {
          feedbackTable = true;
        }
      }
      expect(taskTable).assertTrue();
      expect(feedbackTable).assertTrue();
    });

    it('db_version_is_a_positive_integer', 0, () => {
      // .d.ts 对 RdbStore.version 明确写着「must be an integer greater than 0」，
      // 写成 0 会在 store.version = DB_VERSION 那一行运行时报 401
      expect(DB_VERSION > 0).assertTrue();
      expect(Math.floor(DB_VERSION)).assertEqual(DB_VERSION);
    });
  });
}
