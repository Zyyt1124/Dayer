import { describe, it, expect } from '@ohos/hypium';
import { BiasResult } from '../main/ets/common/EstimateBias';
import { FinishPrediction, predictFinish } from '../main/ets/common/EstimatePrediction';
import { buildCalibrationReport, CalibrationReport, EstimateTrait, TRAIT_CONSERVATIVE_TENTHS, TRAIT_OPTIMISTIC_TENTHS } from '../main/ets/common/CalibrationReport';
import { BiasSample } from '../main/ets/common/EstimateBias';
import { coldStartBias, priorForCategory, resolveBias } from '../main/ets/common/ReferenceClass';

const MINUTE: number = 60000;
const T0: number = 1700000000000;

function s(categoryId: number, est: number, actual: number): BiasSample {
  return new BiasSample(categoryId, est, actual);
}

export default function estimatePredictionTest() {
  describe('EstimatePrediction', () => {

    it('predictFinish_uses_median_ratio_and_reports_delta', 0, () => {
      const bias: BiasResult = new BiasResult(true, 5, 1.5, 1.2, 1.8);
      const p: FinishPrediction | null = predictFinish(T0, 60, bias);
      expect(p !== null).assertTrue();
      if (p !== null) {
        expect(p.predictedMinutes).assertEqual(90);
        expect(p.predictedEnd).assertEqual(T0 + 90 * MINUTE);
        expect(p.deltaMinutes).assertEqual(30);
        expect(p.lowMinutes).assertEqual(72);
        expect(p.highMinutes).assertEqual(108);
      }
    });

    it('predictFinish_returns_null_when_bias_not_ready_or_inputs_invalid', 0, () => {
      expect(predictFinish(T0, 60, BiasResult.notReady(2)) === null).assertTrue();
      expect(predictFinish(0, 60, new BiasResult(true, 3, 1.2, 1, 1.4)) === null).assertTrue();
      expect(predictFinish(T0, 0, new BiasResult(true, 3, 1.2, 1, 1.4)) === null).assertTrue();
    });

    it('predictFinish_never_returns_zero_minutes', 0, () => {
      const p: FinishPrediction | null = predictFinish(T0, 1, new BiasResult(true, 3, 0.2, 0.2, 0.2));
      expect(p !== null).assertTrue();
      if (p !== null) {
        expect(p.predictedMinutes).assertEqual(1);
      }
    });
  });

  describe('CalibrationReport', () => {

    it('empty_samples_are_unknown_and_not_ready', 0, () => {
      const r: CalibrationReport = buildCalibrationReport([]);
      expect(r.overall.ready).assertFalse();
      expect(r.trait).assertEqual(EstimateTrait.UNKNOWN);
      expect(r.categories.length).assertEqual(5);
      expect(r.buckets.length).assertEqual(3);
    });

    it('overall_ratio_and_trait_optimistic', 0, () => {
      // 实际都是预估的 1.5 倍 → 乐观（估低了）
      const samples: BiasSample[] = [
        s(1, 20, 30), s(1, 30, 45), s(1, 40, 60)
      ];
      const r: CalibrationReport = buildCalibrationReport(samples);
      expect(r.overall.ready).assertTrue();
      expect(r.overall.sampleCount).assertEqual(3);
      expect(r.trait).assertEqual(EstimateTrait.OPTIMISTIC);
      expect(r.categories[1].bias.ready).assertTrue();
      expect(r.categories[0].bias.ready).assertFalse();
    });

    it('trait_conservative_and_accurate_boundaries', 0, () => {
      const conservative: BiasSample[] = [s(0, 60, 36), s(0, 60, 36), s(0, 60, 36)];
      expect(buildCalibrationReport(conservative).trait).assertEqual(EstimateTrait.CONSERVATIVE);

      const accurate: BiasSample[] = [s(0, 60, 60), s(0, 60, 60), s(0, 60, 60)];
      expect(buildCalibrationReport(accurate).trait).assertEqual(EstimateTrait.ACCURATE);
    });

    it('buckets_split_samples_by_estimated_minutes', 0, () => {
      // 短任务 3 条（20min），中等 3 条（60min），长任务 3 条（120min）
      const samples: BiasSample[] = [
        s(1, 20, 30), s(1, 20, 30), s(1, 20, 30),
        s(1, 60, 60), s(1, 60, 60), s(1, 60, 60),
        s(1, 120, 180), s(1, 120, 180), s(1, 120, 180)
      ];
      const r: CalibrationReport = buildCalibrationReport(samples);
      expect(r.buckets[0].bias.ready).assertTrue();
      expect(r.buckets[0].bias.medianRatio).assertEqual(1.5);
      expect(r.buckets[1].bias.medianRatio).assertEqual(1);
      expect(r.buckets[2].bias.medianRatio).assertEqual(1.5);
    });

    it('bucket_boundaries_are_inclusive', 0, () => {
      const samples: BiasSample[] = [
        s(0, 30, 30), s(0, 30, 30), s(0, 30, 30),
        s(0, 31, 31), s(0, 31, 31), s(0, 31, 31),
        s(0, 90, 90), s(0, 90, 90), s(0, 90, 90),
        s(0, 91, 91), s(0, 91, 91), s(0, 91, 91)
      ];
      const r: CalibrationReport = buildCalibrationReport(samples);
      expect(r.buckets[0].bias.sampleCount).assertEqual(3);
      expect(r.buckets[1].bias.sampleCount).assertEqual(6);
      expect(r.buckets[2].bias.sampleCount).assertEqual(3);
    });
  });

  describe('ReferenceClass', () => {

    it('coldStartBias_is_ready_with_zero_personal_samples', 0, () => {
      const b: BiasResult = coldStartBias(1);
      expect(b.ready).assertTrue();
      expect(b.sampleCount).assertEqual(0);
      expect(b.medianRatio).assertEqual(priorForCategory(1).medianRatio);
    });

    it('resolveBias_uses_prior_until_three_personal_samples', 0, () => {
      const two: BiasSample[] = [new BiasSample(0, 60, 120), new BiasSample(0, 60, 120)];
      const r2 = resolveBias(two, 0);
      expect(r2.personal).assertFalse();
      expect(r2.result.sampleCount).assertEqual(0);
      expect(r2.result.medianRatio).assertEqual(priorForCategory(0).medianRatio);

      const three: BiasSample[] = [
        new BiasSample(0, 60, 120), new BiasSample(0, 60, 120), new BiasSample(0, 60, 120)
      ];
      const r3 = resolveBias(three, 0);
      expect(r3.personal).assertTrue();
      expect(r3.result.sampleCount).assertEqual(3);
      expect(r3.result.medianRatio).assertEqual(2);
    });
  });
}
