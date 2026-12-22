import { DayRange, dayRangeOf, shiftDays, startOfToday, startOfTomorrow } from './TimeUtil';
import { Task } from '../model/Task';

/**
 * 任务搜索与筛选的纯逻辑（需求文档 三.3）。
 *
 * ⚠️ 本文件禁止 import 任何 @kit 模块，也禁止使用 $r() 资源引用。
 * 本地单测不跑在设备运行时上，这些依赖会让测试无法执行。
 *
 * ============================ 核心设计：SQL 与内存的分界线 ============================
 *
 * 【时间窗 = 成员资格 → 交给 SQL】。换时间窗时页面必须**重新查库**，绝不拿上一份结果过滤 ——
 * 「哪些任务落在这个窗口里」由 SQL 的 OR 谓词决定（创建于窗口 ∪ 结束于窗口），
 * 与 StatsPage.selectWindow 那条注释是同一条规矩。
 *
 * ⚠️ 【已知且接受的口径不一致】三个窗口的**定义并不完全同构**：「今日」走
 * TaskDao.queryByDay(..., true)（QUERY_TODAY_SQL 比另外两个多一个 `OR status IN (0,1)` 分支），
 * 让**未完成的跨天任务不从今天的列表消失**。这不是本页开的口子，而是**首页「今天」的定义** ——
 * 搜索页的「今日」必须与首页今天逐条一致，否则会撞上最糟的失败模式：
 * 首页看得见的任务，进搜索页选「今日」+ 打它的标题，搜不到。
 *
 * 代价是一条边角情形：**「创建于 7 天前之前、至今没做完」的任务会出现在「今日」里，
 * 却不在「近7天」里**（近7天走 queryByRange，只认「创建于区间 ∪ 结束于区间」）。
 * 即 今日 ⊄ 近7天，两个窗口不构成嵌套。两边各自的定义都是对的。
 * TaskDao 的注释已经把话说明白了（queryByRange 那条）：「刻意不复用 queryByDay ——
 * 那个签名里的 includeUnfinished 只对『今天』有意义，硬套会把一个日视图的概念带进窗口视图」。
 * **要改这个口径，改的必须是 DAO 的契约，不是这一页** —— 在这里就地「统一」会静默
 * 破坏上面那条「今日 = 首页今天」的不变量。
 *
 * 【关键词 / 状态 / 优先级 / 分类 = 行的属性 → 本文件】。被查回来的每一行都是 SELECT *，
 * 13 列全取，所以「先筛属性再查库」与「先查库再筛属性」逐行等价。
 * 这条正确性依赖两个**不变量**，破坏任何一个都会从「算错」退化成「静默漏结果」：
 *
 *   1. 这里的谓词**只允许读 Task 自己的字段**。若日后 queryTasks 换成窄 SELECT，
 *      或者新增了一个要靠 JOIN 才算得出来的筛选维度，本文件立刻不再等价于 SQL 过滤。
 *   2. 对应的查询**不允许加 LIMIT / 分页**。一旦分了页，「第 1 页筛完」≠「前 N 条匹配」。
 *
 * 收益是：整个筛选逻辑是纯函数，本地单测能直接覆盖（本工程 199 个用例就是这么攒的）。
 *
 * ============================ 关键词为什么不下推成 SQL LIKE ============================
 *
 * 1. **`%` 和 `_` 在 LIKE 里是通配符**。用户搜「50%」会变成「匹配任意串」，搜「a_b」会匹到
 *    「axb」。要走 SQL 就得自己写 ESCAPE 转义 —— 一个纯粹为了「下推」而引入的正确性陷阱。
 *    内存子串匹配没有这个问题（单测里有一条专门钉住它）。
 * 2. **排序不用重抄**。结果保持 DAO 那个 ORDER BY status, priority, create_time；
 *    新写一条 SQL 就得把排序再写一遍，写漏了就是「搜索页的顺序和首页不一样」。
 * 3. 全表加载**已经是本工程的既成做法**（统计页【全部】、复盘卡都走 queryByRange(0, end)），
 *    不引入新的成本量级。
 *
 * 本文件**不排序**：只做减法，顺序完全由 SQL 决定。日后若要「按相关度排」，
 * 那是给本页新增一个排序口径，不是在这里顺手 sort 一下。
 */

/**
 * 时间窗。**刻意与 TaskStats 的 WINDOW_* 用两套常量**：
 * 那套是统计页的窗口名，这套是搜索页的，混用迟早有人把 statsWindow 喂给搜索页。
 */
export const SEARCH_ALL: number = 0;
export const SEARCH_TODAY: number = 1;
/** 近7天：**滚动**窗口（含今天在内往前推 7 个日历天） */
export const SEARCH_7D: number = 2;
/** 明日：明天的整个日历日 [明日零点, 后天零点) —— 与「明日规划」配合 */
export const SEARCH_TOMORROW: number = 3;
/** 自定义日期：某一个指定日历日，日期由页面通过 customDayStart 传入 */
export const SEARCH_CUSTOM: number = 4;

/**
 * 「这一维不限」的哨兵，四个维度共用。
 * 沿用 EstimateBias.ANY_CATEGORY 的既有约定。-1 不在任何枚举取值范围内
 * （status 0..3 / priority 0..2 / categoryId 0..4），不可能与真实值撞车。
 */
export const FILTER_ANY: number = -1;

/** 一次搜索的全部条件。用 class 而不是对象字面量：arkts-no-untyped-obj-literals 会拒绝后者 */
export class TaskFilter {
  keyword: string;
  status: number;
  priority: number;
  categoryId: number;
  /** 只看星标任务（需求 一.2「星标任务可单独筛选查看」） */
  starredOnly: boolean;

  constructor(keyword: string = '', status: number = FILTER_ANY,
    priority: number = FILTER_ANY, categoryId: number = FILTER_ANY,
    starredOnly: boolean = false) {
    this.keyword = keyword;
    this.status = status;
    this.priority = priority;
    this.categoryId = categoryId;
    this.starredOnly = starredOnly;
  }
}

/**
 * 时间窗 → DayRange（半开区间 [start, end)）。
 *
 * ⚠️ SEARCH_7D 是**滚动 7 天**（[今天-6, 明日零点)），与 TaskStats.WINDOW_WEEK
 * （startOfWeek，周一为始）**语义不同，禁止「统一」**。两者只在今天恰好是周一且
 * 用户只记了本周时相等，任何合并都会让其中一页悄悄少算几天 ——
 * 单测 searchWindow_7d_is_not_calendar_week 就是钉这件事的。
 *
 * SEARCH_ALL 的左边界取 0，沿用「时间戳 0 = 未设置」的哨兵约定；它与
 * statsWindow(now, WINDOW_ALL) 必须逐毫秒相同（单测里有跨模块的交叉断言）。
 */
export function searchWindow(now: number, window: number, customDayStart: number = 0): DayRange {
  const end: number = startOfTomorrow(now);
  if (window === SEARCH_TODAY) {
    return new DayRange(startOfToday(now), end);
  }
  if (window === SEARCH_7D) {
    // -6 不是 -7：含今天在内共 7 个日历天。平移必须走 shiftDays（按日历天），
    // TimeUtil 刻意不提供 MS_PER_DAY 就是防这个。
    return new DayRange(shiftDays(startOfToday(now), -6), end);
  }
  if (window === SEARCH_TOMORROW) {
    return dayRangeOf(shiftDays(startOfToday(now), 1));
  }
  if (window === SEARCH_CUSTOM && customDayStart > 0) {
    return dayRangeOf(customDayStart);
  }
  return new DayRange(0, end);
}

/**
 * 关键词归一化：去首尾空白 + 折叠大小写。空串表示「不限」。
 *
 * ⚠️ **只在本文件里做，绝不要在 TextInput 的 onChange 里做** ——
 * 在那里写 `this.keyword = value.trim()` 会让用户打不出空格、光标乱跳。
 * 输入框里存用户原样打的东西，归一化只发生在判定的那一刻。
 */
export function normalizeKeyword(raw: string): string {
  return raw.trim().toLowerCase();
}

/** 关键词是否命中标题或备注。needle 必须是 normalizeKeyword 过的 */
function matchesKeyword(task: Task, needle: string): boolean {
  return task.title.toLowerCase().indexOf(needle) >= 0
    || task.detail.toLowerCase().indexOf(needle) >= 0;
}

/** 单一判定核心。filterTasks 与 matchTask 共用它，保证两条入口不会走岔 */
function matches(task: Task, needle: string, filter: TaskFilter): boolean {
  if (filter.status !== FILTER_ANY && task.status !== filter.status) {
    return false;
  }
  if (filter.priority !== FILTER_ANY && task.priority !== filter.priority) {
    return false;
  }
  if (filter.categoryId !== FILTER_ANY && task.categoryId !== filter.categoryId) {
    return false;
  }
  if (filter.starredOnly && !task.starred) {
    return false;
  }
  if (needle.length === 0) {
    return true;
  }
  return matchesKeyword(task, needle);
}

/** 单条任务是否满足全部条件。四个维度是 AND 关系 */
export function matchTask(task: Task, filter: TaskFilter): boolean {
  return matches(task, normalizeKeyword(filter.keyword), filter);
}

/**
 * 筛选。**保持入参顺序**（不做任何排序），且**不修改入参数组**。
 *
 * 用 for...of + push 而不是 Array.prototype.filter：一来这是本工程既有手法
 * （TaskStats / ReviewAdvice 全是这么写的），二来「输入数组不被就地改动」
 * 就用不上靠自觉了 —— 压根没有原地操作。
 */
export function filterTasks(tasks: Task[], filter: TaskFilter): Task[] {
  // 关键词只归一化一次，不要每行重算一遍 trim + toLowerCase
  const needle: string = normalizeKeyword(filter.keyword);
  const out: Task[] = [];
  for (const task of tasks) {
    if (matches(task, needle, filter)) {
      out.push(task);
    }
  }
  return out;
}

/**
 * 除时间窗之外的任一维是否被设过。
 *
 * ⚠️ **刻意不含时间窗**。它有两个用途，都跟「有没有筛选条件」有关：
 * 一是决定「清除条件」入口显不显示，二是给页面文案分叉用。
 * 把时间窗算进来的话，用户只是点了一下「今日」就会被说成「你设了筛选条件」——
 * 而「今日/近7天没任务」根本原因是那个时间段里没有任务，不是他填错了什么。
 */
export function isFilterActive(filter: TaskFilter): boolean {
  if (normalizeKeyword(filter.keyword).length > 0) {
    return true;
  }
  return filter.status !== FILTER_ANY
    || filter.priority !== FILTER_ANY
    || filter.categoryId !== FILTER_ANY
    || filter.starredOnly;
}

/**
 * 已设条件的**维数**（含时间范围，最多 5）。搜索页「筛选」开关上的角标用它。
 *
 * ⚠️ 口径与 isFilterActive **故意不同**：那个**不含 range**（它服务于空态文案分叉 ——
 * 用户只是点了「今日」，不该被说成「你设了筛选条件」）；这个**含 range**，
 * 因为面板一旦折叠，range 就是用户最容易忘掉的一维：它连查库口径都换了，
 * 「今日下搜不到」和「全部下搜不到」是两件完全不同的事。
 *
 * range 单独作为参数传进来，是因为 TaskFilter 这个类里**刻意没有 range 字段**：
 * range 决定「成员资格」（走 SQL 的 queryByRange / queryByDay），另外四维是「行属性」
 * （走内存过滤），在页面里本来就是两套状态，见文件头注释。
 *
 * 空态文案仍然由 isFilterActive 分叉，不要拿这个函数的返回值去判 —— `count > 0`
 * 会把「只是选了今日」也算成「设了条件」。单测 activeFilterCount_counts_the_range_unlike_isFilterActive
 * 就是钉这两个口径不许被合并的。
 */
export function activeFilterCount(filter: TaskFilter, range: number): number {
  let count: number = 0;
  if (normalizeKeyword(filter.keyword).length > 0) {
    count++;
  }
  if (range !== SEARCH_ALL) {
    count++;
  }
  if (filter.status !== FILTER_ANY) {
    count++;
  }
  if (filter.priority !== FILTER_ANY) {
    count++;
  }
  if (filter.categoryId !== FILTER_ANY) {
    count++;
  }
  if (filter.starredOnly) {
    count++;
  }
  return count;
}
