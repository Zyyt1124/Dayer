import { describe, it, expect } from '@ohos/hypium';
import {
  activeFilterCount,
  FILTER_ANY,
  filterTasks,
  isFilterActive,
  matchTask,
  normalizeKeyword,
  searchWindow,
  SEARCH_7D,
  SEARCH_ALL,
  SEARCH_CUSTOM,
  SEARCH_TODAY,
  SEARCH_TOMORROW,
  TaskFilter
} from '../main/ets/common/TaskFilter';
import { DayRange, startOfWeek } from '../main/ets/common/TimeUtil';
import { statsWindow, WINDOW_ALL } from '../main/ets/common/TaskStats';
import { Task, TaskCategory, TaskPriority, TaskStatus } from '../main/ets/model/Task';

/** 任取一个固定时刻，不依赖真实当前时间，测试才是可重复的 */
const T0: number = 1700000000000;

/** 2026-06-10 是周三（TaskStats.test 里也是同一个锚点） */
const WEDNESDAY: number = new Date(2026, 5, 10, 15, 30, 0).getTime();
/** 2026-06-14 是周日 */
const SUNDAY: number = new Date(2026, 5, 14, 9, 0, 0).getTime();

function makeTask(title: string, detail: string, status: number,
  priority: number, categoryId: number): Task {
  const t: Task = new Task();
  t.title = title;
  t.detail = detail;
  t.status = status;
  t.priority = priority;
  t.categoryId = categoryId;
  return t;
}

/** 一条好认的默认任务：中优先级、工作类、待开始、无备注 */
function simpleTask(title: string): Task {
  return makeTask(title, '', TaskStatus.NOT_STARTED, TaskPriority.MEDIUM, TaskCategory.WORK);
}

export default function taskFilterTest() {
  describe('TaskFilter', () => {

    // ---- 时间窗 ----

    it('searchWindow_all_starts_at_zero_and_ends_tomorrow', 0, () => {
      const range: DayRange = searchWindow(WEDNESDAY, SEARCH_ALL);
      expect(range.start).assertEqual(0);
      const end: Date = new Date(range.end);
      expect(end.getDate()).assertEqual(11);
      expect(end.getHours()).assertEqual(0);
    });

    it('searchWindow_all_agrees_with_statsWindow_all', 0, () => {
      // 跨模块交叉断言：搜索页的「全部」与统计页的「全部」必须是同一个区间，
      // 否则两个页面会对同一份数据给出不同的「全部」条数
      const mine: DayRange = searchWindow(WEDNESDAY, SEARCH_ALL);
      const theirs: DayRange = statsWindow(WEDNESDAY, WINDOW_ALL);
      expect(mine.start).assertEqual(theirs.start);
      expect(mine.end).assertEqual(theirs.end);
    });

    it('searchWindow_today_is_one_calendar_day', 0, () => {
      const range: DayRange = searchWindow(WEDNESDAY, SEARCH_TODAY);
      const start: Date = new Date(range.start);
      const end: Date = new Date(range.end);
      expect(start.getDate()).assertEqual(10);
      expect(start.getHours()).assertEqual(0);
      expect(start.getMinutes()).assertEqual(0);
      expect(end.getDate()).assertEqual(11);
      expect(end.getHours()).assertEqual(0);
    });

    it('searchWindow_7d_covers_seven_calendar_days', 0, () => {
      // 含今天在内共 7 天 → 周三 6-10 往前推 6 天是 6-04
      const range: DayRange = searchWindow(WEDNESDAY, SEARCH_7D);
      const start: Date = new Date(range.start);
      expect(start.getDate()).assertEqual(4);
      expect(start.getHours()).assertEqual(0);
      expect(new Date(range.end).getDate()).assertEqual(11);
    });

    it('searchWindow_7d_is_not_calendar_week', 0, () => {
      // 这是本文件最要紧的一条断言：SEARCH_7D 是**滚动** 7 天，不是「本周」。
      // 周三这天两者差 4 天 —— 谁要是把 searchWindow 与 statsWindow 「统一」掉，
      // 这条会立刻红
      const range: DayRange = searchWindow(WEDNESDAY, SEARCH_7D);
      expect(new Date(range.start).getDate()).assertEqual(4);
      expect(new Date(startOfWeek(WEDNESDAY)).getDate()).assertEqual(8);
      expect(range.start === startOfWeek(WEDNESDAY)).assertFalse();
    });

    it('searchWindow_7d_is_seven_days_on_a_sunday_too', 0, () => {
      // 周日是「本周」最容易算错的临界点；滚动 7 天不该受周几影响
      const range: DayRange = searchWindow(SUNDAY, SEARCH_7D);
      const start: Date = new Date(range.start);
      expect(start.getDate()).assertEqual(8);
      expect(start.getDay()).assertEqual(1);
      expect(new Date(range.end).getDate()).assertEqual(15);
    });

    it('searchWindow_7d_crosses_month_boundary', 0, () => {
      // 2026-03-03 往前 6 天要落到 2 月
      const anchor: number = new Date(2026, 2, 3, 10, 0, 0).getTime();
      const start: Date = new Date(searchWindow(anchor, SEARCH_7D).start);
      expect(start.getMonth()).assertEqual(1);
      expect(start.getDate()).assertEqual(25);
    });

    // ---- 关键词归一化 ----

    it('normalizeKeyword_trims_and_folds_case', 0, () => {
      expect(normalizeKeyword('  Fix BUG  ')).assertEqual('fix bug');
    });

    it('normalizeKeyword_of_blank_is_empty', 0, () => {
      expect(normalizeKeyword('')).assertEqual('');
      expect(normalizeKeyword('   ')).assertEqual('');
      expect(normalizeKeyword(' \t ')).assertEqual('');
    });

    // ---- 关键词匹配 ----

    it('filterTasks_matches_title', 0, () => {
      const rows: Task[] = [simpleTask('写周报'), simpleTask('复习高数')];
      const hit: Task[] = filterTasks(rows, new TaskFilter('周报'));
      expect(hit.length).assertEqual(1);
      expect(hit[0].title).assertEqual('写周报');
    });

    it('filterTasks_matches_detail_too', 0, () => {
      // 需求原文：通过任务标题、**备注**快速检索
      const rows: Task[] = [
        simpleTask('写周报'),
        makeTask('开会', '带上季度数据', TaskStatus.NOT_STARTED, TaskPriority.MEDIUM, TaskCategory.WORK)
      ];
      const hit: Task[] = filterTasks(rows, new TaskFilter('季度数据'));
      expect(hit.length).assertEqual(1);
      expect(hit[0].title).assertEqual('开会');
    });

    it('filterTasks_keyword_is_case_insensitive', 0, () => {
      const rows: Task[] = [simpleTask('Fix BUG')];
      expect(filterTasks(rows, new TaskFilter('bug')).length).assertEqual(1);
      expect(filterTasks(rows, new TaskFilter('BUG')).length).assertEqual(1);
      expect(filterTasks(rows, new TaskFilter('fIx')).length).assertEqual(1);
    });

    it('filterTasks_keyword_is_trimmed', 0, () => {
      const rows: Task[] = [simpleTask('写周报')];
      expect(filterTasks(rows, new TaskFilter('  周报  ')).length).assertEqual(1);
    });

    it('filterTasks_blank_keyword_matches_everything', 0, () => {
      const rows: Task[] = [simpleTask('a'), simpleTask('b')];
      expect(filterTasks(rows, new TaskFilter('')).length).assertEqual(2);
      expect(filterTasks(rows, new TaskFilter('    ')).length).assertEqual(2);
    });

    it('filterTasks_keyword_not_found_yields_nothing', 0, () => {
      const rows: Task[] = [simpleTask('写周报')];
      expect(filterTasks(rows, new TaskFilter('不存在的词')).length).assertEqual(0);
    });

    it('filterTasks_percent_and_underscore_are_literal_characters', 0, () => {
      // 这一条钉死「关键词不走 SQL LIKE」这个决策：
      // 在 LIKE 里 % 会匹配任意串、_ 会匹配任意单字符，于是搜「%」会命中**全部**任务。
      // 内存子串匹配必须把它们当普通字符。
      const rows: Task[] = [
        simpleTask('完成 50% 的进度'),
        simpleTask('axb'),
        makeTask('a_b', '', TaskStatus.NOT_STARTED, TaskPriority.MEDIUM, TaskCategory.WORK)
      ];

      const percent: Task[] = filterTasks(rows, new TaskFilter('%'));
      expect(percent.length).assertEqual(1);
      expect(percent[0].title).assertEqual('完成 50% 的进度');

      const underscore: Task[] = filterTasks(rows, new TaskFilter('_'));
      expect(underscore.length).assertEqual(1);
      expect(underscore[0].title).assertEqual('a_b');
    });

    it('filterTasks_matches_a_task_whose_title_is_empty', 0, () => {
      const rows: Task[] = [
        makeTask('', '只写在备注里', TaskStatus.NOT_STARTED, TaskPriority.MEDIUM, TaskCategory.WORK)
      ];
      expect(filterTasks(rows, new TaskFilter('备注')).length).assertEqual(1);
      expect(filterTasks(rows, new TaskFilter('标题')).length).assertEqual(0);
    });

    // ---- 三个属性维度 ----

    it('filterTasks_status_matches_exactly', 0, () => {
      const rows: Task[] = [
        makeTask('a', '', TaskStatus.NOT_STARTED, TaskPriority.MEDIUM, TaskCategory.WORK),
        makeTask('b', '', TaskStatus.COMPLETED, TaskPriority.MEDIUM, TaskCategory.WORK),
        makeTask('c', '', TaskStatus.COMPLETED, TaskPriority.MEDIUM, TaskCategory.WORK)
      ];
      const hit: Task[] = filterTasks(rows, new TaskFilter('', TaskStatus.COMPLETED));
      expect(hit.length).assertEqual(2);
      expect(hit[0].title).assertEqual('b');
      expect(hit[1].title).assertEqual('c');
    });

    it('filterTasks_priority_matches_exactly', 0, () => {
      const rows: Task[] = [
        makeTask('a', '', TaskStatus.NOT_STARTED, TaskPriority.HIGH, TaskCategory.WORK),
        makeTask('b', '', TaskStatus.NOT_STARTED, TaskPriority.LOW, TaskCategory.WORK)
      ];
      const hit: Task[] = filterTasks(rows, new TaskFilter('', FILTER_ANY, TaskPriority.HIGH));
      expect(hit.length).assertEqual(1);
      expect(hit[0].title).assertEqual('a');
    });

    it('filterTasks_category_matches_exactly', 0, () => {
      const rows: Task[] = [
        makeTask('a', '', TaskStatus.NOT_STARTED, TaskPriority.MEDIUM, TaskCategory.STUDY),
        makeTask('b', '', TaskStatus.NOT_STARTED, TaskPriority.MEDIUM, TaskCategory.FITNESS)
      ];
      const hit: Task[] = filterTasks(rows, new TaskFilter('', FILTER_ANY, FILTER_ANY, TaskCategory.FITNESS));
      expect(hit.length).assertEqual(1);
      expect(hit[0].title).assertEqual('b');
    });

    it('filterTasks_ANY_disables_that_dimension', 0, () => {
      const rows: Task[] = [simpleTask('a'), simpleTask('b')];
      const wide: TaskFilter = new TaskFilter('', FILTER_ANY, FILTER_ANY, FILTER_ANY);
      expect(filterTasks(rows, wide).length).assertEqual(2);
    });

    // ---- 组合 ----

    it('filterTasks_dimensions_combine_with_and', 0, () => {
      const rows: Task[] = [
        makeTask('全中', '', TaskStatus.COMPLETED, TaskPriority.HIGH, TaskCategory.STUDY),
        makeTask('状态不对', '', TaskStatus.UNFINISHED, TaskPriority.HIGH, TaskCategory.STUDY),
        makeTask('优先级不对', '', TaskStatus.COMPLETED, TaskPriority.LOW, TaskCategory.STUDY),
        makeTask('分类不对', '', TaskStatus.COMPLETED, TaskPriority.HIGH, TaskCategory.WORK)
      ];
      const filter: TaskFilter = new TaskFilter('', TaskStatus.COMPLETED, TaskPriority.HIGH, TaskCategory.STUDY);
      const hit: Task[] = filterTasks(rows, filter);
      expect(hit.length).assertEqual(1);
      expect(hit[0].title).assertEqual('全中');
    });

    it('filterTasks_keyword_and_chips_combine', 0, () => {
      const rows: Task[] = [
        makeTask('周报 A', '', TaskStatus.COMPLETED, TaskPriority.MEDIUM, TaskCategory.WORK),
        makeTask('周报 B', '', TaskStatus.UNFINISHED, TaskPriority.MEDIUM, TaskCategory.WORK)
      ];
      const filter: TaskFilter = new TaskFilter('周报', TaskStatus.COMPLETED);
      expect(filterTasks(rows, filter).length).assertEqual(1);
    });

    it('matchTask_agrees_with_filterTasks', 0, () => {
      // 两条入口共用一份判定核心，这条断言防它们日后走岔
      const a: Task = makeTask('周报', '带上数据', TaskStatus.COMPLETED, TaskPriority.HIGH, TaskCategory.WORK);
      const b: Task = makeTask('周报', '带上数据', TaskStatus.UNFINISHED, TaskPriority.HIGH, TaskCategory.WORK);
      const filter: TaskFilter = new TaskFilter(' 数据 ', TaskStatus.COMPLETED);

      expect(matchTask(a, filter)).assertTrue();
      expect(matchTask(b, filter)).assertFalse();
      expect(filterTasks([a, b], filter).length).assertEqual(1);
    });

    // ---- 不变量 ----

    it('filterTasks_preserves_input_order', 0, () => {
      // 本页不做任何排序：顺序完全由 SQL 的 ORDER BY 决定，这里只做减法
      const rows: Task[] = [simpleTask('c'), simpleTask('a'), simpleTask('b')];
      const hit: Task[] = filterTasks(rows, new TaskFilter(''));
      expect(hit[0].title).assertEqual('c');
      expect(hit[1].title).assertEqual('a');
      expect(hit[2].title).assertEqual('b');
    });

    it('filterTasks_does_not_mutate_input', 0, () => {
      const rows: Task[] = [simpleTask('a'), simpleTask('b'), simpleTask('c')];
      const first: Task = rows[0];
      const hit: Task[] = filterTasks(rows, new TaskFilter('a'));

      expect(hit.length).assertEqual(1);
      expect(rows.length).assertEqual(3);
      expect(rows[0] === first).assertTrue();
      expect(rows[0].title).assertEqual('a');
      expect(rows[2].title).assertEqual('c');
    });

    it('filterTasks_of_empty_array_is_empty', 0, () => {
      expect(filterTasks([], new TaskFilter('任意')).length).assertEqual(0);
    });

    // ---- isFilterActive ----

    it('isFilterActive_is_false_for_the_default_filter', 0, () => {
      expect(isFilterActive(new TaskFilter())).assertFalse();
    });

    it('isFilterActive_ignores_the_whitespace_only_keyword', 0, () => {
      // 用户打了一串空格：结果和没打一样，就不该说「你设了筛选条件」
      expect(isFilterActive(new TaskFilter('    '))).assertFalse();
    });

    it('isFilterActive_is_true_for_each_dimension', 0, () => {
      expect(isFilterActive(new TaskFilter('周报'))).assertTrue();
      expect(isFilterActive(new TaskFilter('', TaskStatus.COMPLETED))).assertTrue();
      expect(isFilterActive(new TaskFilter('', FILTER_ANY, TaskPriority.HIGH))).assertTrue();
      expect(isFilterActive(new TaskFilter('', FILTER_ANY, FILTER_ANY, TaskCategory.LIFE))).assertTrue();
    });

    it('isFilterActive_tracks_partial_clearing', 0, () => {
      const filter: TaskFilter = new TaskFilter('周报', TaskStatus.COMPLETED, TaskPriority.HIGH);
      filter.status = FILTER_ANY;
      expect(isFilterActive(filter)).assertTrue();
      filter.keyword = '';
      filter.priority = FILTER_ANY;
      expect(isFilterActive(filter)).assertFalse();
    });

    // ---- activeFilterCount ----

    it('activeFilterCount_is_zero_for_the_default_filter', 0, () => {
      expect(activeFilterCount(new TaskFilter(), SEARCH_ALL)).assertEqual(0);
    });

    it('activeFilterCount_counts_the_range_unlike_isFilterActive', 0, () => {
      // 这一条是 activeFilterCount 存在的全部理由：面板折叠后 range 是最容易被忘掉的一维，
      // 所以角标必须把它算进去；而 isFilterActive 为了空态文案分叉必须把它排除在外。
      // 两个口径**故意不同**，谁把它们「统一」了，要么角标失灵、要么空态文案说谎。
      const plain: TaskFilter = new TaskFilter();
      expect(isFilterActive(plain)).assertFalse();
      expect(activeFilterCount(plain, SEARCH_TODAY)).assertEqual(1);
      expect(activeFilterCount(plain, SEARCH_7D)).assertEqual(1);
    });

    it('activeFilterCount_counts_every_dimension', 0, () => {
      // 五个维度全设满 = 5。三维属性 + 关键词 + range，一个都不能漏
      const all: TaskFilter = new TaskFilter('周报', TaskStatus.COMPLETED, TaskPriority.HIGH, TaskCategory.LIFE);
      expect(activeFilterCount(all, SEARCH_7D)).assertEqual(5);
    });

    it('activeFilterCount_ignores_a_whitespace_only_keyword', 0, () => {
      // 与 isFilterActive 同口径：只打了空格等于什么都没填，角标不该因此亮起来
      expect(activeFilterCount(new TaskFilter('   '), SEARCH_ALL)).assertEqual(0);
    });

    it('activeFilterCount_tracks_partial_clearing', 0, () => {
      const filter: TaskFilter = new TaskFilter('周报', TaskStatus.COMPLETED);
      expect(activeFilterCount(filter, SEARCH_TODAY)).assertEqual(3);
      filter.status = FILTER_ANY;
      expect(activeFilterCount(filter, SEARCH_TODAY)).assertEqual(2);
      filter.keyword = '';
      expect(activeFilterCount(filter, SEARCH_ALL)).assertEqual(0);
    });

    // ---- 新增的时间窗：明日 / 自定义日期 ----

    it('searchWindow_tomorrow_is_the_next_calendar_day', 0, () => {
      const range: DayRange = searchWindow(WEDNESDAY, SEARCH_TOMORROW);
      expect(range.start).assertEqual(new Date(2026, 5, 11, 0, 0, 0).getTime());
      expect(range.end).assertEqual(new Date(2026, 5, 12, 0, 0, 0).getTime());
    });

    it('searchWindow_custom_uses_the_supplied_day_start', 0, () => {
      const day: number = new Date(2026, 5, 3, 0, 0, 0).getTime();
      const range: DayRange = searchWindow(WEDNESDAY, SEARCH_CUSTOM, day);
      expect(range.start).assertEqual(day);
      expect(range.end).assertEqual(new Date(2026, 5, 4, 0, 0, 0).getTime());
    });

    it('searchWindow_custom_without_a_date_falls_back_to_all', 0, () => {
      const range: DayRange = searchWindow(WEDNESDAY, SEARCH_CUSTOM, 0);
      const all: DayRange = searchWindow(WEDNESDAY, SEARCH_ALL);
      expect(range.start).assertEqual(all.start);
      expect(range.end).assertEqual(all.end);
    });

    // ---- 星标筛选 ----

    it('starredOnly_keeps_only_starred_tasks', 0, () => {
      const a: Task = makeTask('星标任务', '', TaskStatus.NOT_STARTED, TaskPriority.MEDIUM, TaskCategory.WORK);
      a.starred = true;
      const b: Task = makeTask('普通任务', '', TaskStatus.NOT_STARTED, TaskPriority.MEDIUM, TaskCategory.WORK);
      const filter: TaskFilter = new TaskFilter('', FILTER_ANY, FILTER_ANY, FILTER_ANY, true);
      const out: Task[] = filterTasks([a, b], filter);
      expect(out.length).assertEqual(1);
      expect(out[0].title).assertEqual('星标任务');
    });

    it('starredOnly_participates_in_filter_active_and_count', 0, () => {
      const filter: TaskFilter = new TaskFilter('', FILTER_ANY, FILTER_ANY, FILTER_ANY, true);
      expect(isFilterActive(filter)).assertTrue();
      expect(activeFilterCount(filter, SEARCH_ALL)).assertEqual(1);
      expect(activeFilterCount(filter, SEARCH_TODAY)).assertEqual(2);
    });

    it('default_filter_does_not_filter_by_star', 0, () => {
      const plain: Task = makeTask('普通任务', '', TaskStatus.NOT_STARTED, TaskPriority.MEDIUM, TaskCategory.WORK);
      expect(matchTask(plain, new TaskFilter())).assertTrue();
    });
  });
}
