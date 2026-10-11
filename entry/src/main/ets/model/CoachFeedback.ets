/**
 * 用户对一条估时建议的表态。
 *
 * UNSPECIFIED **只活在页面内存里，永不落库** —— 库里的 outcome 只可能是 ADOPTED 或 REJECTED。
 * 「用户没理那条建议」因此不是一行数据，而是**根本没有行**。
 * 这是刻意的：把「没看」和「不认同」混成一类会稀释掉真实信号，而这份数据的全部价值
 * 就在于后续校准 —— 而校准依赖的正是「用户明确说了不」这个动作。
 */
export enum CoachOutcome {
  UNSPECIFIED = 0,
  ADOPTED = 1,
  REJECTED = 2
}

/**
 * 一行建议反馈。
 *
 * 所有字段非可选且带默认值，理由同 Task：relationalStore 的 ValueType 不含 undefined，
 * 字段可空会让 ValuesBucket 无法构造。
 *
 * `taskId` 既是主键，也是「这条反馈属于哪条任务」的唯一联结点 —— 下一片算
 * 「采纳建议之后到底有没有变准」要用它把本表与 task 表联起来。
 *
 * `suggestedMinutes` 记的是**用户表态那一刻卡片上显示的值**，不是保存时重算出来的值：
 * 建议会随着用户改动预估/分类而重算，保存时再读会记下一个用户从未见过的数。
 */
export class CoachFeedback {
  taskId: number = 0;
  categoryId: number = 0;
  /** 用户表态那一刻卡片上显示的建议预留分钟数 */
  suggestedMinutes: number = 0;
  /** 用户最终保存的预估分钟数 */
  chosenMinutes: number = 0;
  outcome: number = CoachOutcome.UNSPECIFIED;
  /** 落库时刻。本表的这一列永远有值，不像 task 表那样需要「未设置」这一档 */
  createTime: number = 0;
}
