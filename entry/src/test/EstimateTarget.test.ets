import { describe, it, expect } from '@ohos/hypium';
import {
  EstimateTargetResult,
  EstimateTargetStatus,
  MAX_TARGET_MINUTES,
  estimateMinutesToTarget,
  floorToMinute,
  suggestedTargetTime
} from '../main/ets/common/EstimateTarget';
import { MS_PER_MINUTE } from '../main/ets/common/TimeUtil';

/**
 * 固定锚点，且带 23.456 秒的零头 —— ceil 与 round 的差别只有在「不是整分钟」的时刻
 * 才看得出来。用 Date.now() 会让这些用例随跑的时刻随机变红。
 */
const NOW: number = new Date(2026, 5, 10, 9, 17, 23, 456).getTime();
const M: number = MS_PER_MINUTE;

export default function estimateTargetTest() {
  describe('EstimateTarget', () => {

    it('exact_24h_is_allowed', 0, () => {
      // 上限含边界：恰好 24 小时放行。改成 >= 会让这条红。
      const r: EstimateTargetResult = estimateMinutesToTarget(NOW + MAX_TARGET_MINUTES * M, NOW);

      expect(r.status).assertEqual(EstimateTargetStatus.OK);
      expect(r.minutes).assertEqual(1440);
    });

    it('one_ms_past_24h_is_too_far', 0, () => {
      // 多 1 毫秒就越线 —— 上限卡的是算出来的分钟数，不是「差不多」。
      const r: EstimateTargetResult = estimateMinutesToTarget(NOW + MAX_TARGET_MINUTES * M + 1, NOW);

      expect(r.status).assertEqual(EstimateTargetStatus.TOO_FAR);
      expect(r.minutes).assertEqual(0);
    });

    it('just_under_24h_ceils_to_the_cap', 0, () => {
      // 1439 分 1 毫秒：ceil 之后就是 1440，仍然合法。在边界上算错的成本是一次误拒。
      const r: EstimateTargetResult = estimateMinutesToTarget(NOW + 1439 * M + 1, NOW);

      expect(r.status).assertEqual(EstimateTargetStatus.OK);
      expect(r.minutes).assertEqual(1440);
    });

    it('exactly_now_is_not_in_future', 0, () => {
      // 不挡的话 ceil(0) = 0，0 > 1440 为 false，会以 OK / 0 返回，
      // 最后被保存校验说成「预计耗时要大于 0 分钟」—— 与用户刚选的时间对不上。
      const r: EstimateTargetResult = estimateMinutesToTarget(NOW, NOW);

      expect(r.status).assertEqual(EstimateTargetStatus.NOT_IN_FUTURE);
      expect(r.minutes).assertEqual(0);
    });

    it('one_ms_in_the_past_is_not_in_future', 0, () => {
      const r: EstimateTargetResult = estimateMinutesToTarget(NOW - 1, NOW);

      expect(r.status).assertEqual(EstimateTargetStatus.NOT_IN_FUTURE);
      expect(r.minutes).assertEqual(0);
    });

    it('one_ms_ahead_is_one_minute', 0, () => {
      // ★ 取 round 会得 0 —— 用户选了个未来时刻却被判「要大于 0 分钟」。
      const r: EstimateTargetResult = estimateMinutesToTarget(NOW + 1, NOW);

      expect(r.status).assertEqual(EstimateTargetStatus.OK);
      expect(r.minutes).assertEqual(1);
    });

    it('exact_minutes_are_not_inflated', 0, () => {
      // 整分钟不该被我方的 ceil 抬起（零头只来自 NOW 自己的秒/毫秒，这里 delta 是整分钟）。
      const r: EstimateTargetResult = estimateMinutesToTarget(NOW + 90 * M, NOW);

      expect(r.status).assertEqual(EstimateTargetStatus.OK);
      expect(r.minutes).assertEqual(90);
    });

    it('one_ms_over_a_minute_ceils_up', 0, () => {
      // ★ round 会得 1，ceil 得 2。预估是承诺：宁可多算 1 分钟，不可少算。
      const r: EstimateTargetResult = estimateMinutesToTarget(NOW + M + 1, NOW);

      expect(r.status).assertEqual(EstimateTargetStatus.OK);
      expect(r.minutes).assertEqual(2);
    });

    it('errors_never_carry_minutes', 0, () => {
      // 两种失败态的 minutes 都必须恒为 0：调用方漏判状态时写进输入框的是 0，
      // 会被保存校验拦下；若带一个「看起来合理」的数，就会静默存进去。
      const tooFar: EstimateTargetResult = estimateMinutesToTarget(NOW + 1441 * M, NOW);
      const past: EstimateTargetResult = estimateMinutesToTarget(NOW - M, NOW);

      expect(tooFar.minutes).assertEqual(0);
      expect(past.minutes).assertEqual(0);
    });

    it('nan_target_is_not_in_future_without_nan_minutes', 0, () => {
      // 若判空写成 targetTime <= now，NaN 会以 OK / NaN 返回，再一路写进输入框。
      const r: EstimateTargetResult = estimateMinutesToTarget(Number.NaN, NOW);

      expect(r.status).assertEqual(EstimateTargetStatus.NOT_IN_FUTURE);
      expect(r.minutes).assertEqual(0);
      expect(Number.isNaN(r.minutes)).assertFalse();
    });

    it('far_future_target_is_too_far_not_nan', 0, () => {
      // 对话框允许选到 2100 年，不能让这个值在数学上出问题。
      const r: EstimateTargetResult = estimateMinutesToTarget(new Date(2100, 11, 31).getTime(), NOW);

      expect(r.status).assertEqual(EstimateTargetStatus.TOO_FAR);
      expect(r.minutes).assertEqual(0);
    });

    it('floor_to_minute_truncates_seconds_and_millis', 0, () => {
      // 23.456 秒的零头必须被抹掉，否则上限边界会随时分秒漂移。
      expect(floorToMinute(NOW)).assertEqual(NOW - 23456);
      // 幂等：对齐过的值再对齐不移动
      expect(floorToMinute(floorToMinute(NOW))).assertEqual(floorToMinute(NOW));
      expect(floorToMinute(M - 1)).assertEqual(0);
      expect(floorToMinute(0)).assertEqual(0);
    });

    it('suggested_target_round_trips_the_current_estimate', 0, () => {
      // 打开对话框不改直接确定，算回来必须还是用户原来的预估。
      // 这条同时钉住「种子从整分钟起步」——从裸 now 起步会差 1 分钟。
      const estimates: number[] = [1, 15, 60, 90, 1440];
      for (const est of estimates) {
        const target: number = suggestedTargetTime(NOW, est);
        const r: EstimateTargetResult = estimateMinutesToTarget(target, NOW);
        expect(r.status).assertEqual(EstimateTargetStatus.OK);
        expect(r.minutes).assertEqual(est);
      }
    });

    it('suggested_target_for_zero_estimate_is_one_minute_ahead', 0, () => {
      // 预估为 0 时若从 now 起步，一确定就报「目标时间要晚于现在」—— 什么都没做却报错。
      const target: number = suggestedTargetTime(NOW, 0);

      expect(target).assertEqual(floorToMinute(NOW) + M);
      const r: EstimateTargetResult = estimateMinutesToTarget(target, NOW);
      expect(r.status).assertEqual(EstimateTargetStatus.OK);
      expect(r.minutes).assertEqual(1);
    });

    it('suggested_target_above_the_cap_is_rejected_on_accept', 0, () => {
      // 预估 9999 是输入框能打出来的数；切到目标模式直接确定时，必须被上限挡住而不是写进去。
      const target: number = suggestedTargetTime(NOW, 9999);

      expect(estimateMinutesToTarget(target, NOW).status).assertEqual(EstimateTargetStatus.TOO_FAR);
    });

    it('max_target_minutes_is_a_whole_number_of_hours', 0, () => {
      // 提示文案是「最多 %d 小时」，参数是本值 / 60。不能被 60 整除就会出现「9.5 小时」。
      expect(MAX_TARGET_MINUTES % 60).assertEqual(0);
      expect(MAX_TARGET_MINUTES).assertEqual(1440);
    });

  });
}
