/**
 * 由「预计完成时间点」反推预计耗时。
 *
 * 需求一.1 的第二种录入方式：用户选年月日+具体时刻，系统算出「从现在到那一刻」多少分钟。
 * 这个数会被原样写进 task.estimated_minutes，算错了不会有任何报错提醒你 ——
 * 所以和 TimeUtil / EstimateBias 一样抽成纯函数，由 entry/src/test 的本地单测直接覆盖。
 *
 * ⚠️ 本文件禁止 import 任何 @kit 模块，也禁止使用 $r() 资源引用。
 * 只依赖 TimeUtil 的 MS_PER_MINUTE（毫秒/分钟换算的唯一来源）。
 */
import { MS_PER_MINUTE } from './TimeUtil';

/**
 * 预计耗时上限：24 小时。
 *
 * ⚠️ 提示文案 error_target_too_far 里的「%d 小时」由本值 / 60 传参，
 * 因此本值必须是 60 的整数倍，否则会显示一个不整的小时数（有用例钉住）。
 */
export const MAX_TARGET_MINUTES: number = 1440;

/** 预计耗时的两种录入方式。DURATION = 0 是页面默认值，因此不改变任何既有行为 */
export enum EstimateMode {
  DURATION = 0,
  TARGET = 1
}

/** 反向计算的结果状态。只有 OK 时 minutes 才可被使用 */
export enum EstimateTargetStatus {
  OK = 0,
  /** 目标时刻早于或等于现在 */
  NOT_IN_FUTURE = 1,
  /** 向上取整后的分钟数超过 MAX_TARGET_MINUTES */
  TOO_FAR = 2
}

/** 用 class 而不是对象字面量：ArkTS 不允许无类型的对象字面量 */
export class EstimateTargetResult {
  status: EstimateTargetStatus;
  /**
   * 仅在 OK 时有效；其余状态恒为 0 —— 调用方漏判状态时写进去的是 0
   * （会被保存校验拦下），而不是一个看起来像模像样的垃圾值。
   */
  minutes: number;

  constructor(status: EstimateTargetStatus, minutes: number) {
    this.status = status;
    this.minutes = minutes;
  }
}

/**
 * 按「整分钟」向下对齐（秒/毫秒归零）。
 *
 * 对话框只让用户选到分钟，但 onDateAccept 返回的 Date 的秒/毫秒可能继承自 selected
 * （SDK 只承诺时分来自选择器）。一律抹掉，targetAt 恒为整分钟，上限的边界才是确定的。
 */
export function floorToMinute(timestamp: number): number {
  return Math.floor(timestamp / MS_PER_MINUTE) * MS_PER_MINUTE;
}

/**
 * 目标时刻 + 现在 → 预计耗时（分钟）。
 *
 * 取 ceil 而不是 round，三条理由：
 *  1. 不足半分钟的差值用 round 会得 0 —— 用户明明选了一个未来时刻，保存时却被
 *     「预计耗时要大于 0 分钟」拦下。ceil 保证任何正的差值至少 1 分钟。
 *  2. 预估是一个承诺：向下取整会让「现在 + 预估」早于用户选定的目标时刻，
 *     等于系统悄悄把用户的截止线往前挪。宁可多算不足 1 分钟，也不可少算。
 *  3. 边界因此是脆的：恰好 1440 分钟放行，多 1 毫秒就超限。
 *
 * 判空写成 `!(targetTime > now)` 而不是 `targetTime <= now`：NaN 参与的两个比较都为 false，
 * 后者会让 NaN 一路走到 minutes = NaN，且 `NaN > 1440` 也是 false，最后以 OK 返回 NaN。
 */
export function estimateMinutesToTarget(targetTime: number, now: number): EstimateTargetResult {
  if (!(targetTime > now)) {
    return new EstimateTargetResult(EstimateTargetStatus.NOT_IN_FUTURE, 0);
  }
  const minutes: number = Math.ceil((targetTime - now) / MS_PER_MINUTE);
  if (minutes > MAX_TARGET_MINUTES) {
    return new EstimateTargetResult(EstimateTargetStatus.TOO_FAR, 0);
  }
  return new EstimateTargetResult(EstimateTargetStatus.OK, minutes);
}

/**
 * 打开对话框时的默认选中时刻。
 *
 * 从「整分钟(now) + max(当前预估, 1) 分钟」起步，有三个作用：
 *  1. 用户不改直接确定时，算回来正好等于他原来的预估（不足 1 分钟的零头被 ceil 抵消）。
 *     若从裸 now 起步，预估 60 的人一确定就会看到 60 变成 1。
 *  2. 预估为 0 时落在下一整分钟，避免「一确定就报目标时间要晚于现在」。
 *  3. 调用方对「已经过期的旧目标」改用本函数，不会把一个过去时刻摆回默认值。
 */
export function suggestedTargetTime(now: number, estimateMinutes: number): number {
  const minutes: number = estimateMinutes > 0 ? estimateMinutes : 1;
  return floorToMinute(now) + minutes * MS_PER_MINUTE;
}
