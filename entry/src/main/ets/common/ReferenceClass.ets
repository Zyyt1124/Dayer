import { BiasResult, BiasSample, estimateBias, MIN_SAMPLES } from './EstimateBias';

/**
 * 冷启动「参考类」起步倍率。
 *
 * 问题：新用户刚装好 App，自己的历史记录是 0 条，如果只按个人历史算，
 * 最核心的「估时参考 / 预测完成时刻」在第一次使用时完全看不到 ——
 * 看起来就像个普通待办。这里给每个内置分类一组保守的起步参考倍率，
 * **只在你自己的同类记录不足 3 条时临时使用**，并在界面上明确标注「通用起步参考」；
 * 一旦个人记录够数，自动换成你自己的中位倍率。
 *
 * 这些数字是产品冷启动的默认先验值（不是宣称的统计结论），纯函数、可单测。
 */
export class ReferencePrior {
  categoryId: number;
  medianRatio: number;
  ratioLow: number;
  ratioHigh: number;

  constructor(categoryId: number, medianRatio: number, ratioLow: number, ratioHigh: number) {
    this.categoryId = categoryId;
    this.medianRatio = medianRatio;
    this.ratioLow = ratioLow;
    this.ratioHigh = ratioHigh;
  }
}

const PRIORS: ReferencePrior[] = [
  new ReferencePrior(0, 1.25, 1.0, 1.6),   // 工作
  new ReferencePrior(1, 1.35, 1.1, 1.8),   // 学习
  new ReferencePrior(2, 1.15, 0.9, 1.5),   // 生活
  new ReferencePrior(3, 1.00, 0.8, 1.3),   // 娱乐
  new ReferencePrior(4, 0.95, 0.8, 1.2)    // 健身
];

export function priorForCategory(categoryId: number): ReferencePrior {
  for (const p of PRIORS) {
    if (p.categoryId === categoryId) {
      return p;
    }
  }
  return PRIORS[0];
}

/** 把某分类的起步参考包装成与个人统计同形的 BiasResult（sampleCount=0 表示它不是个人数据） */
export function coldStartBias(categoryId: number): BiasResult {
  const prior: ReferencePrior = priorForCategory(categoryId);
  return new BiasResult(true, 0, prior.medianRatio, prior.ratioLow, prior.ratioHigh);
}

/** 解析结果：personal 为 false 表示当前用的是通用起步参考，而不是用户自己的历史 */
export class ResolvedBias {
  result: BiasResult;
  personal: boolean;

  constructor(result: BiasResult, personal: boolean) {
    this.result = result;
    this.personal = personal;
  }
}

/**
 * 优先用个人历史（样本 ≥ MIN_SAMPLES 才算数），否则退回通用起步参考。
 */
export function resolveBias(samples: BiasSample[], categoryId: number): ResolvedBias {
  const personal: BiasResult = estimateBias(samples, categoryId);
  if (personal.ready && personal.sampleCount >= MIN_SAMPLES) {
    return new ResolvedBias(personal, true);
  }
  return new ResolvedBias(coldStartBias(categoryId), false);
}
