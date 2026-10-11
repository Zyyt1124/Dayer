/*
 * 端侧推理模块（infer.hsp）与 ArkTS 参考实现的**逐位对拍**。
 *
 * 为什么要有这个文件：原生算子（infer/src/main/cpp/napi_module.cpp）是
 * common/EstimateBias.ets 的**镜像**。ArkTS 那一份已经被 235 条本地单测钉死了，
 * 所以只要证明「原生算出来的和 ArkTS 一模一样」，原生这一份的可信度就**转移**过来了 ——
 * 不用把 EstimateBias.test.ets 的用例再抄一遍。
 *
 * ⚠️ 这是**设备端**测试，不是本地单测：本地单测跑不在设备运行时上、加载不了 .so。
 * 所以它放在 src/ohosTest 而不是 src/test。
 *
 * ⚠️ 断言的是**完全相等**而不是近似相等。两边算的是同一串双精度运算
 * （连插值表达式的结合顺序都照抄了），能过就说明真的一致；给个 1e-9 的容差
 * 反而会把「结合顺序漂了」这类真缺陷放过去。
 */
import { describe, it, expect } from '@ohos/hypium';
import { ANY_CATEGORY, BiasResult, BiasSample, estimateBias } from '../../../main/ets/common/EstimateBias';
import { biasOf, BiasOutcome } from 'infer';

/** 分类常量。只用于构造样本，取值本身不影响对拍 */
const CAT_A: number = 0;
const CAT_B: number = 1;

/**
 * 同一组输入分别喂给原生与 ArkTS，断言五个字段**逐位相等**。
 * 平行数组是原生边界的形状；BiasSample[] 是 ArkTS 边界的形状。
 */
function assertSame(name: string, estimates: number[], actuals: number[],
                    categories: number[], target: number): BiasOutcome {
  const samples: BiasSample[] = [];
  for (let i = 0; i < estimates.length; i++) {
    samples.push(new BiasSample(categories[i], estimates[i], actuals[i]));
  }
  const reference: BiasResult = estimateBias(samples, target);
  const native: BiasOutcome = biasOf(estimates, actuals, categories, target);

  expect(native.ready).assertEqual(reference.ready);
  expect(native.sampleCount).assertEqual(reference.sampleCount);
  expect(native.medianRatio).assertEqual(reference.medianRatio);
  expect(native.ratioLow).assertEqual(reference.ratioLow);
  expect(native.ratioHigh).assertEqual(reference.ratioHigh);
  return native;
}

/** n 条「预估 base、实际 actual」的同类样本 */
function repeat(count: number, category: number, base: number, actual: number): number[][] {
  const estimates: number[] = [];
  const actuals: number[] = [];
  const categories: number[] = [];
  for (let i = 0; i < count; i++) {
    estimates.push(base);
    actuals.push(actual);
    categories.push(category);
  }
  return [estimates, actuals, categories];
}

export default function nativeBiasTest() {
  describe('nativeBiasTest', () => {

    it('native_bias_empty_matches_not_ready', 0, () => {
      const got: BiasOutcome = assertSame('empty', [], [], [], CAT_A);
      expect(got.ready).assertFalse();
      expect(got.sampleCount).assertEqual(0);
    });

    it('native_bias_below_min_samples_matches', 0, () => {
      // 1 条、2 条都不到 MIN_SAMPLES(3)，两边都该给 notReady，且 sampleCount 要一致
      const one: number[][] = repeat(1, CAT_A, 100, 140);
      expect(assertSame('one', one[0], one[1], one[2], CAT_A).sampleCount).assertEqual(1);

      const two: number[][] = repeat(2, CAT_A, 100, 140);
      expect(assertSame('two', two[0], two[1], two[2], CAT_A).sampleCount).assertEqual(2);
    });

    it('native_bias_exactly_min_samples_matches', 0, () => {
      // 3 条：percentile 里 lower === upper，走的是捷径分支
      const three: number[][] = repeat(3, CAT_A, 100, 140);
      const got: BiasOutcome = assertSame('three', three[0], three[1], three[2], CAT_A);
      expect(got.ready).assertTrue();
      expect(got.sampleCount).assertEqual(3);
      // 绝对钉一次：光靠「两边相等」挡不住「两边一起错」。140/100 与字面量 1.4 是同一个双精度数
      expect(got.medianRatio).assertEqual(1.4);
      expect(got.ratioLow).assertEqual(1.4);
      expect(got.ratioHigh).assertEqual(1.4);
    });

    it('native_bias_four_samples_interpolates', 0, () => {
      // 4 条才第一次踏进真正的线性插值分支（lower !== upper）
      const got: BiasOutcome = assertSame('four',
        [100, 100, 100, 100], [100, 200, 300, 400], [CAT_A, CAT_A, CAT_A, CAT_A], CAT_A);
      expect(got.ready).assertTrue();
      expect(got.sampleCount).assertEqual(4);
    });

    it('native_bias_five_samples_interpolates', 0, () => {
      const got: BiasOutcome = assertSame('five',
        [100, 100, 100, 100, 100], [100, 110, 130, 250, 500], [CAT_A, CAT_A, CAT_A, CAT_A, CAT_A], CAT_A);
      expect(got.ready).assertTrue();
      expect(got.sampleCount).assertEqual(5);
    });

    it('native_bias_clamps_high_ratio', 0, () => {
      // 10 倍远超 MAX_RATIO(5)：夹紧常量一旦在 C++ 侧漂开，这一条立刻红
      const got: BiasOutcome = assertSame('clamp-high',
        [100, 100, 100], [1000, 1000, 1000], [CAT_A, CAT_A, CAT_A], CAT_A);
      expect(got.medianRatio).assertEqual(5);
      expect(got.ratioLow).assertEqual(5);
      expect(got.ratioHigh).assertEqual(5);
    });

    it('native_bias_clamps_low_ratio', 0, () => {
      // 0.01 倍远低于 MIN_RATIO(0.2)
      const got: BiasOutcome = assertSame('clamp-low',
        [1000, 1000, 1000], [10, 10, 10], [CAT_A, CAT_A, CAT_A], CAT_A);
      expect(got.medianRatio).assertEqual(0.2);
      expect(got.ratioLow).assertEqual(0.2);
      expect(got.ratioHigh).assertEqual(0.2);
    });

    it('native_bias_mixed_clamped_and_normal', 0, () => {
      // 夹紧与不夹紧混在一起：中位数落在夹紧后的那一堆里
      const got: BiasOutcome = assertSame('mixed',
        [100, 100, 100, 100, 100], [1000, 200, 300, 400, 500],
        [CAT_A, CAT_A, CAT_A, CAT_A, CAT_A], CAT_A);
      expect(got.ready).assertTrue();
      expect(got.sampleCount).assertEqual(5);
    });

    it('native_bias_filters_by_category', 0, () => {
      // 目标分类只有 1 条，另一个分类有 10 条：必须只认那 1 条
      const estimates: number[] = [100];
      const actuals: number[] = [140];
      const categories: number[] = [CAT_A];
      for (let i = 0; i < 10; i++) {
        estimates.push(100);
        actuals.push(999);
        categories.push(CAT_B);
      }
      const got: BiasOutcome = assertSame('filter-thin', estimates, actuals, categories, CAT_A);
      expect(got.ready).assertFalse();
      expect(got.sampleCount).assertEqual(1);
    });

    it('native_bias_filters_by_category_enough_samples', 0, () => {
      const estimates: number[] = [100, 100, 100, 100];
      const actuals: number[] = [100, 200, 300, 400];
      const categories: number[] = [CAT_A, CAT_A, CAT_A, CAT_A];
      for (let i = 0; i < 10; i++) {
        estimates.push(100);
        actuals.push(999);
        categories.push(CAT_B);
      }
      const got: BiasOutcome = assertSame('filter-ready', estimates, actuals, categories, CAT_A);
      expect(got.ready).assertTrue();
      expect(got.sampleCount).assertEqual(4);
    });

    it('native_bias_any_category_counts_everything', 0, () => {
      const got: BiasOutcome = assertSame('any',
        [100, 100, 100, 100], [100, 200, 300, 400],
        [CAT_A, CAT_B, CAT_A, CAT_B], ANY_CATEGORY);
      expect(got.sampleCount).assertEqual(4);
    });

    it('native_bias_skips_invalid_samples', 0, () => {
      // 预估为 0 / 实际为 0 的样本算不出比值，两边都要剔除，sampleCount 也要对上
      const got: BiasOutcome = assertSame('invalid',
        [0, 100, 100, 100, 100], [120, 0, 200, 200, 200],
        [CAT_A, CAT_A, CAT_A, CAT_A, CAT_A], CAT_A);
      expect(got.sampleCount).assertEqual(3);
    });

    it('native_bias_skips_invalid_samples_below_min', 0, () => {
      const got: BiasOutcome = assertSame('invalid-below-min',
        [0, 100], [0, 0], [CAT_A, CAT_A], CAT_A);
      expect(got.ready).assertFalse();
      expect(got.sampleCount).assertEqual(0);
    });

    it('native_bias_is_order_independent', 0, () => {
      // 排序正确性：打乱输入顺序，结果必须不变
      const ascending: BiasOutcome = assertSame('asc',
        [100, 100, 100, 100], [100, 200, 300, 400], [CAT_A, CAT_A, CAT_A, CAT_A], CAT_A);
      const shuffled: BiasOutcome = assertSame('shuffled',
        [100, 100, 100, 100], [400, 100, 300, 200], [CAT_A, CAT_A, CAT_A, CAT_A], CAT_A);
      expect(shuffled.medianRatio).assertEqual(ascending.medianRatio);
      expect(shuffled.ratioLow).assertEqual(ascending.ratioLow);
      expect(shuffled.ratioHigh).assertEqual(ascending.ratioHigh);
    });

    it('native_bias_large_sample_matches', 0, () => {
      // 51 条：分位数落在两条之间，走完整的插值路径
      const estimates: number[] = [];
      const actuals: number[] = [];
      const categories: number[] = [];
      for (let i = 0; i < 51; i++) {
        estimates.push(100);
        actuals.push(100 + i * 7);
        categories.push(CAT_A);
      }
      const got: BiasOutcome = assertSame('large', estimates, actuals, categories, CAT_A);
      expect(got.ready).assertTrue();
      expect(got.sampleCount).assertEqual(51);
    });

    it('native_bias_realistic_history_matches', 0, () => {
      // 一组更像真实历史的数据：预估长短不一、倍率参差、跨分类
      const got: BiasOutcome = assertSame('realistic',
        [15, 30, 60, 60, 120, 240, 60, 30], [20, 25, 90, 55, 150, 400, 45, 60],
        [CAT_A, CAT_A, CAT_A, CAT_A, CAT_A, CAT_A, CAT_B, CAT_B], CAT_A);
      expect(got.ready).assertTrue();
      expect(got.sampleCount).assertEqual(6);
    });
  });
}
