import { BiasResult } from './EstimateBias';
import { MS_PER_MINUTE } from './TimeUtil';

/**
 * 按「同类任务的历史中位倍率」预测一个正在计时的任务大约几点做完。
 *
 * 这是 Dayer 的「事前/事中纠偏」：不是等做完才告诉你超时了，
 * 而是用你自己的历史节奏，在任务进行中给出一个更贴近实际的完成时刻。
 * 不 import @kit、不用 $r；边界可单测。
 */
export class FinishPrediction {
  /** 预测总耗时（分钟）= round(预估 × 中位倍率)，至少 1 分钟 */
  predictedMinutes: number;
  /** 预测完成时刻（毫秒时间戳）= 开始时间 + 预测总耗时 */
  predictedEnd: number;
  /** 预测总耗时 − 预估分钟（正数=会比预估晚，负数=会比预估早） */
  deltaMinutes: number;
  /** 四分位下界换算出的偏快时长 */
  lowMinutes: number;
  /** 四分位上界换算出的坏尾巴时长 */
  highMinutes: number;

  constructor(predictedMinutes: number, predictedEnd: number, deltaMinutes: number,
              lowMinutes: number, highMinutes: number) {
    this.predictedMinutes = predictedMinutes;
    this.predictedEnd = predictedEnd;
    this.deltaMinutes = deltaMinutes;
    this.lowMinutes = lowMinutes;
    this.highMinutes = highMinutes;
  }
}

/**
 * @param startTime        任务实际开始时间戳（>0）
 * @param estimatedMinutes 任务预计耗时（>0）
 * @param bias             该分类的历史倍率统计；未就绪（样本 <3）时返回 null
 */
export function predictFinish(startTime: number, estimatedMinutes: number,
                              bias: BiasResult): FinishPrediction | null {
  if (!bias.ready || startTime <= 0 || estimatedMinutes <= 0) {
    return null;
  }
  const predictedMinutes: number = Math.max(1, Math.round(estimatedMinutes * bias.medianRatio));
  const lowMinutes: number = Math.max(1, Math.round(estimatedMinutes * bias.ratioLow));
  const highMinutes: number = Math.max(1, Math.round(estimatedMinutes * bias.ratioHigh));
  return new FinishPrediction(
    predictedMinutes,
    startTime + predictedMinutes * MS_PER_MINUTE,
    predictedMinutes - estimatedMinutes,
    lowMinutes,
    highMinutes
  );
}
