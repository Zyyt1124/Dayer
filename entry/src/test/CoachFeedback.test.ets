import { describe, it, expect } from '@ohos/hypium';
import { computeCoachStats, CoachStats } from '../main/ets/common/CoachStats';
import { CoachFeedback, CoachOutcome } from '../main/ets/model/CoachFeedback';
import { CoachFeedbackCol, CREATE_COACH_FEEDBACK_SQL, TABLE_COACH_FEEDBACK }
  from '../main/ets/data/CoachFeedbackSchema';

/** 造一行反馈。只关心 outcome 的用例可以不动别的位置字段 */
function row(outcome: number): CoachFeedback {
  const fb: CoachFeedback = new CoachFeedback();
  fb.taskId = 1;
  fb.categoryId = 0;
  fb.suggestedMinutes = 60;
  fb.chosenMinutes = 60;
  fb.outcome = outcome;
  fb.createTime = 1000;
  return fb;
}

export default function coachFeedbackTest() {
  describe('CoachFeedback', () => {

    it('empty_rows_give_an_all_zero_result', 0, () => {
      const stats: CoachStats = computeCoachStats([]);
      expect(stats.adoptedCount).assertEqual(0);
      expect(stats.rejectedCount).assertEqual(0);
      expect(stats.totalCount).assertEqual(0);
    });

    it('single_adoption_counts_once', 0, () => {
      const stats: CoachStats = computeCoachStats([row(CoachOutcome.ADOPTED)]);
      expect(stats.adoptedCount).assertEqual(1);
      expect(stats.rejectedCount).assertEqual(0);
      expect(stats.totalCount).assertEqual(1);
    });

    it('single_rejection_counts_once', 0, () => {
      const stats: CoachStats = computeCoachStats([row(CoachOutcome.REJECTED)]);
      expect(stats.adoptedCount).assertEqual(0);
      expect(stats.rejectedCount).assertEqual(1);
      expect(stats.totalCount).assertEqual(1);
    });

    it('mixed_rows_are_tallied_into_two_buckets', 0, () => {
      const rows: CoachFeedback[] = [
        row(CoachOutcome.ADOPTED),
        row(CoachOutcome.REJECTED),
        row(CoachOutcome.ADOPTED),
        row(CoachOutcome.ADOPTED),
        row(CoachOutcome.REJECTED)
      ];
      const stats: CoachStats = computeCoachStats(rows);
      expect(stats.adoptedCount).assertEqual(3);
      expect(stats.rejectedCount).assertEqual(2);
      expect(stats.totalCount).assertEqual(5);
    });

    it('unexpressed_outcome_is_ignored_entirely', 0, () => {
      // UNSPECIFIED 只该活在页面内存里，永不落库。万一它出现在库里（例如手工改过数据），
      // 也必须两边都不计 —— 否则分母会虚高、比率失真。
      const stats: CoachStats = computeCoachStats([
        row(CoachOutcome.UNSPECIFIED),
        row(CoachOutcome.ADOPTED)
      ]);
      expect(stats.adoptedCount).assertEqual(1);
      expect(stats.rejectedCount).assertEqual(0);
      expect(stats.totalCount).assertEqual(1);
    });

    it('unknown_outcome_values_are_ignored', 0, () => {
      // 将来若加了新的 outcome 档位而统计忘了同步，宁可少算也不要算错
      const stats: CoachStats = computeCoachStats([
        row(7), row(-1), row(99), row(CoachOutcome.REJECTED)
      ]);
      expect(stats.adoptedCount).assertEqual(0);
      expect(stats.rejectedCount).assertEqual(1);
      expect(stats.totalCount).assertEqual(1);
    });

    it('total_is_always_the_sum_of_the_two_buckets', 0, () => {
      // 恒等式：totalCount 由两个桶相加得出，不是另一个独立计数器，因此不可能漂开
      const cases: CoachFeedback[][] = [
        [],
        [row(CoachOutcome.ADOPTED)],
        [row(CoachOutcome.UNSPECIFIED), row(CoachOutcome.REJECTED)],
        [row(3), row(CoachOutcome.ADOPTED), row(CoachOutcome.REJECTED)]
      ];
      for (const rows of cases) {
        const stats: CoachStats = computeCoachStats(rows);
        expect(stats.totalCount).assertEqual(stats.adoptedCount + stats.rejectedCount);
      }
    });

    it('result_does_not_depend_on_row_order', 0, () => {
      const rows: CoachFeedback[] = [
        row(CoachOutcome.ADOPTED),
        row(CoachOutcome.REJECTED),
        row(CoachOutcome.REJECTED),
        row(CoachOutcome.ADOPTED)
      ];
      const reversed: CoachFeedback[] = [];
      for (let i = rows.length - 1; i >= 0; i--) {
        reversed.push(rows[i]);
      }
      const a: CoachStats = computeCoachStats(rows);
      const b: CoachStats = computeCoachStats(reversed);
      expect(b.adoptedCount).assertEqual(a.adoptedCount);
      expect(b.rejectedCount).assertEqual(a.rejectedCount);
      expect(b.totalCount).assertEqual(a.totalCount);
    });

    it('the_table_name_is_coach_feedback', 0, () => {
      expect(TABLE_COACH_FEEDBACK).assertEqual('coach_feedback');
    });

    it('every_column_constant_appears_in_the_create_sql', 0, () => {
      // ⚠️ 这条是本片**唯一**能在本地把 DAO 的错按住的测试。
      // CoachFeedbackDao 依赖 @kit.ArkData，本地单测够不着它；列名常量与建表语句写岔了
      // 只会在设备上运行时才炸。这里断言两者对得上，把这类错提前到本地。
      const cols: string[] = [
        CoachFeedbackCol.TASK_ID,
        CoachFeedbackCol.CATEGORY_ID,
        CoachFeedbackCol.SUGGESTED_MINUTES,
        CoachFeedbackCol.CHOSEN_MINUTES,
        CoachFeedbackCol.OUTCOME,
        CoachFeedbackCol.CREATE_TIME
      ];
      for (const col of cols) {
        expect(CREATE_COACH_FEEDBACK_SQL.indexOf(col) >= 0).assertTrue();
      }
    });

    it('task_id_is_the_primary_key', 0, () => {
      // 「一个任务最多一行表态」由主键结构性保证，而不是靠页面里先删再插的纪律。
      // 这条断言就是把它钉死 —— 去掉 PRIMARY KEY，CoachFeedbackDao.replace() 的
      // ON_CONFLICT_REPLACE 就会退化成「每次表态多一行」，而屏幕上完全看不出来。
      const expected: string = `${CoachFeedbackCol.TASK_ID} INTEGER PRIMARY KEY`;
      expect(CREATE_COACH_FEEDBACK_SQL.indexOf(expected) >= 0).assertTrue();
    });

    it('create_sql_is_idempotent', 0, () => {
      // Migration.test.ets 的 every_step_is_itself_idempotent_sql 也会查这条，
      // 但那要等到它被登记进 MIGRATIONS 才生效；这里就地再钉一次，让本文件的读者不必跳出去看
      expect(CREATE_COACH_FEEDBACK_SQL.indexOf('IF NOT EXISTS') >= 0).assertTrue();
    });
  });
}
