/**
 * NavDestination 的路由名与跳转参数。
 *
 * 参数必须用 class 实例，不能用对象字面量 —— ArkTS 的 arkts-no-untyped-obj-literals
 * 规则会拒绝，因为 NavPathStack 的 param 上下文类型是 unknown/Object。
 */

export const ROUTE_TASK_EDIT: string = 'TaskEdit';
export const ROUTE_TASK_DETAIL: string = 'TaskDetail';
/**
 * 统计页。它**不收任何参数**（时间窗口是页内状态），但压栈时仍会带一个
 * TaskRouteParam —— PageMap 的第二个形参声明成了 TaskRouteParam，传别的类型过不了类型检查，
 * 而为此新造一个空参数类不如复用现成的（详情页路由也是这么复用它的）。
 */
export const ROUTE_STATS: string = 'Stats';

/**
 * 任务搜索与筛选（需求文档 三.3）。与统计页一样**不收任何参数**
 * （时间窗、关键词、三个筛选维度都是页内状态），压栈时仍会带一个 TaskRouteParam，
 * 只为让 PageMap 的签名对得上。
 *
 * ⚠️ 与统计页唯一的区别：本页**需要 pathStack** —— 结果行要能点进详情页。
 */
export const ROUTE_SEARCH: string = 'Search';
/** 每日时间轴 / 明日规划（收 pathStack，用来压新建/详情页） */
export const ROUTE_TIMELINE: string = 'Timeline';
/** 批量管理 */
export const ROUTE_BATCH: string = 'Batch';
/** 标签管理 */
export const ROUTE_TAGS: string = 'TagManage';
/** 设置 */
export const ROUTE_SETTINGS: string = 'Settings';
/** 估时校准报告 */
export const ROUTE_CALIBRATION: string = 'Calibration';

/** 跳转参数只带 id，目标页自己去 DAO 查最新数据，避免在栈上传递会过期的对象快照 */
export class TaskRouteParam {
  taskId: number;

  /**
   * 新任务的创建时间戳；**0 = 用此刻**（沿用 Task 里「时间戳 0 表示未设置」的哨兵约定）。
   *
   * 只有「首页翻到历史日后补记」这一条路会填它，填的是**那一天的本地零点** ——
   * queryByDay 的归档口径是「创建于该日」，零点必然落在 [那天, 次日) 区间内，
   * 任务于是归到那一天。详情页路由复用同一个类，但它永远不读这个字段。
   */
  createTime: number;

  constructor(taskId: number, createTime: number = 0) {
    this.taskId = taskId;
    this.createTime = createTime;
  }
}
