import { ANY_CATEGORY, BiasResult, BiasSample, estimateBias, MIN_SAMPLES } from './EstimateBias';

/**
 * 「估时校准报告」的纯计算：把所有已完成且有计时的任务汇总成一份估时体检。
 *
 * 回答三个问题：
 * 1. 我整体是估得太乐观（实际 > 预估）、太保守，还是估得准？—— overall + trait
 * 2. 哪种大小的任务最容易估偏？—— buckets（短/中/长按预估分钟分段）
 * 3. 哪类任务偏得最多？—— categories（内置 5 个分类）
 *
 * 不 import @kit、不用 $r；阈值与 ReviewAdvice 的漂移判断对齐（十倍位 >=12 乐观、<=8 保守）。
 */

/** 估时风格 */
export enum EstimateTrait {
  UNKNOWN = 0,
  /** 实际通常比预估长：估得太乐观 */
  OPTIMISTIC = 1,
  /** 实际通常比预估短：留的余量太多，偏保守 */
  CONSERVATIVE = 2,
  /** 中位倍率接近 1：估得比较准 */
  ACCURATE = 3
}

export const TRAIT_OPTIMISTIC_TENTHS: number = 12;
export const TRAIT_CONSERVATIVE_TENTHS: number = 8;

/** 任务大小分桶：按预计耗时（分钟）划分 */
export class SizeBucket {
  /** 'short' / 'medium' / 'long' */
  code: string;
  minEstimate: number;
  maxEstimate: number;
  bias: BiasResult;

  constructor(code: string, minEstimate: number, maxEstimate: number, bias: BiasResult) {
    this.code = code;
    this.minEstimate = minEstimate;
    this.maxEstimate = maxEstimate;
    this.bias = bias;
  }
}

/** 单个分类的偏差 */
export class CategoryBias {
  categoryId: number;
  bias: BiasResult;

  constructor(categoryId: number, bias: BiasResult) {
    this.categoryId = categoryId;
    this.bias = bias;
  }
}

export class CalibrationReport {
  overall: BiasResult;
  buckets: SizeBucket[];
  categories: CategoryBias[];
  trait: EstimateTrait;

  constructor(overall: BiasResult, buckets: SizeBucket[], categories: CategoryBias[], trait: EstimateTrait) {
    this.overall = overall;
    this.buckets = buckets;
    this.categories = categories;
    this.trait = trait;
  }
}

function traitOf(bias: BiasResult): EstimateTrait {
  if (!bias.ready) {
    return EstimateTrait.UNKNOWN;
  }
  const tenths: number = Math.round(bias.medianRatio * 10);
  if (tenths >= TRAIT_OPTIMISTIC_TENTHS) {
    return EstimateTrait.OPTIMISTIC;
  }
  if (tenths <= TRAIT_CONSERVATIVE_TENTHS) {
    return EstimateTrait.CONSERVATIVE;
  }
  return EstimateTrait.ACCURATE;
}

function samplesWithEstimateRange(samples: BiasSample[], minEst: number, maxEst: number): BiasSample[] {
  const out: BiasSample[] = [];
  for (const s of samples) {
    if (s.estimatedMinutes >= minEst && s.estimatedMinutes <= maxEst) {
      out.push(s);
    }
  }
  return out;
}

/**
 * 生成报告。没有任何样本时各 BiasResult 都是 notReady；
 * 分类固定返回 5 个内置分类（0–4），样本不足的 ready=false，由界面显示「样本还不够」。
 */
export function buildCalibrationReport(samples: BiasSample[]): CalibrationReport {
  const overall: BiasResult = estimateBias(samples, ANY_CATEGORY);

  const shortBias: BiasResult = estimateBias(samplesWithEstimateRange(samples, 1, 30), ANY_CATEGORY);
  const mediumBias: BiasResult = estimateBias(samplesWithEstimateRange(samples, 31, 90), ANY_CATEGORY);
  const longBias: BiasResult = estimateBias(samplesWithEstimateRange(samples, 91, 1440), ANY_CATEGORY);
  const buckets: SizeBucket[] = [
    new SizeBucket('short', 1, 30, shortBias),
    new SizeBucket('medium', 31, 90, mediumBias),
    new SizeBucket('long', 91, 1440, longBias)
  ];

  const categories: CategoryBias[] = [];
  for (let c = 0; c < 5; c++) {
    categories.push(new CategoryBias(c, estimateBias(samples, c)));
  }
  return new CalibrationReport(overall, buckets, categories, traitOf(overall));
}

/** 样本数是否达到给出结论的门槛 */
export function hasEnoughSamples(bias: BiasResult): boolean {
  return bias.ready && bias.sampleCount >= MIN_SAMPLES;
}
