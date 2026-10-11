import { CoachFeedback, CoachOutcome } from '../model/CoachFeedback';

/**
 * 「用户对估时建议采纳得怎么样」的统计。
 *
 * ⚠️ 与 TimeUtil / TaskStats / ReviewAdvice 同一条边界：本文件禁止 import 任何 @kit 模块，
 * 也禁止使用 $r() 资源引用 —— 本地单测跑不在设备运行时上，这些依赖会让测试无法执行。
 * 抽成纯函数而不是写在页面里，是为了让「采纳率怎么算」这件事能被 entry/src/test/ 直接钉住。
 *
 * ⚠️ **分母的口径要说清楚**：totalCount 是「**已表态**的建议数」，不是「**展示过**的建议数」。
 * 因为用户不表态就不落库（「没看」与「不认同」是两回事，混在一起会稀释真实信号），
 * 所以一个对建议不信任、干脆不理它的用户，会让这个比率偏高。
 * 页面上因此必须把分母写成「已表态 N 次」，而不是含糊的「采纳率」—— 这是本工程
 * 「分母必须看得见」那条口径在文案上的落地。
 *
 * 刻意**不设**最小样本门槛：这是一个**描述**（「你采纳了多少」），不是一条**行动指令**
 * （对比 ReviewAdvice 的 MIN_SETTLED=5，那里更严是因为建议会驱动用户改变行为）。
 * 页面的准入门是「至少有一次表态」，由调用方用 totalCount > 0 控制。
 */
export class CoachStats {
  adoptedCount: number = 0;
  rejectedCount: number = 0;
  /** 表态总数。恒等于两个桶之和（见 computeCoachStats），单独放着是为了让分母在页面上看得见 */
  totalCount: number = 0;
}

/**
 * 折出采纳统计。
 *
 * `totalCount` 由两个桶**相加得出**，而不是另起一个计数器 —— 这样
 * 「totalCount === adoptedCount + rejectedCount」是**恒等式**，不是一条需要另外维护的约定。
 */
export function computeCoachStats(rows: CoachFeedback[]): CoachStats {
  const stats: CoachStats = new CoachStats();
  for (const row of rows) {
    if (row.outcome === CoachOutcome.ADOPTED) {
      stats.adoptedCount++;
    } else if (row.outcome === CoachOutcome.REJECTED) {
      stats.rejectedCount++;
    }
    // 其余值（UNSPECIFIED，以及将来万一出现的未知值）一律不计。
    // 不把它们塞进任何一个桶，否则分母会虚高、比率会失真。
  }
  stats.totalCount = stats.adoptedCount + stats.rejectedCount;
  return stats;
}
