/**
 * Dayer 端侧推理模块（infer.hsp）的 ArkTS 绑定层。
 *
 * 职责只有一件：把原生那个「进裸数组、出裸数组」的边界，还原成带类型的对象。
 * 算法本身在 src/main/cpp/napi_module.cpp；**语义所有者**是 entry 的 common/EstimateBias.ets，
 * 本模块与它的一致性由 entry/src/ohosTest 的「逐位对拍」测试保证。
 *
 * ⚠️ 依赖方向单向：entry → infer。本文件**不得** import entry 的任何东西
 * （包括 BiasSample / BiasResult）—— 所以原生边界才只收裸数组。
 *
 * ⚠️ 架构边界：原生调用**只允许从 entry 的 views/ 发起**。
 * entry 的 common/TaskStats.ets 与 common/ReviewAdvice.ets 也在调 estimateBias，
 * 但它们被 entry/src/test 的**本地单测** import，而本地单测跑不在设备运行时上、
 * **加载不了 .so** —— 原生调用一旦渗进 common/，那 235 条单测会成片红。
 */
import nativeInfer from 'libinfer.so';

/** 原生返回数组的槽位。与 cpp/napi_module.cpp 的 kOut* 常量一一对应 */
const SLOT_READY: number = 0;
const SLOT_SAMPLE_COUNT: number = 1;
const SLOT_MEDIAN: number = 2;
const SLOT_RATIO_LOW: number = 3;
const SLOT_RATIO_HIGH: number = 4;

/** 不限分类时传给 biasOf 的哨兵值，与 EstimateBias.ANY_CATEGORY 同值。刻意在本模块再写一遍。 */
export const ANY_CATEGORY: number = -1;

/**
 * 统计结果。字段语义与 entry 的 BiasResult 一一对应，但这是本模块自己的类型 ——
 * 两边各持一份，靠对拍测试保证语义不漂。
 *
 * ready 为 false 时数值字段一律不可解读（此时倍率一律 1.0，表示「就按你估的来」）。
 */
export class BiasOutcome {
  ready: boolean;
  /** 真正参与统计的样本条数（已剔除非法值） */
  sampleCount: number;
  /** 中位倍率 = 实际 ÷ 预估 */
  medianRatio: number;
  /** 四分位下界 */
  ratioLow: number;
  /** 四分位上界 */
  ratioHigh: number;

  constructor(ready: boolean, sampleCount: number,
              medianRatio: number, ratioLow: number, ratioHigh: number) {
    this.ready = ready;
    this.sampleCount = sampleCount;
    this.medianRatio = medianRatio;
    this.ratioLow = ratioLow;
    this.ratioHigh = ratioHigh;
  }
}

/**
 * 用原生算子统计「你这类任务通常是预估的几倍」。
 *
 * @param estimates       每条历史样本的预估分钟数
 * @param actuals         对应的实际分钟数
 * @param categoryIds     对应的分类 id
 * @param targetCategory  只统计这一分类；传 ANY_CATEGORY(-1) 表示不限分类
 *
 * 三个数组必须等长，否则原生侧抛错。原生取不到结果时**直接抛出、不吞** ——
 * 由调用方（entry 的编辑页）决定是回退到 ArkTS 实现还是报错，本模块不替它做决定。
 */
export function biasOf(estimates: number[], actuals: number[],
                       categoryIds: number[], targetCategory: number): BiasOutcome {
  const raw: number[] = nativeInfer.biasOf(estimates, actuals, categoryIds, targetCategory);
  return new BiasOutcome(raw[SLOT_READY] === 1, raw[SLOT_SAMPLE_COUNT],
    raw[SLOT_MEDIAN], raw[SLOT_RATIO_LOW], raw[SLOT_RATIO_HIGH]);
}
