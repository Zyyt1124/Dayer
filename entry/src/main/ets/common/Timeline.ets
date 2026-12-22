import { Task } from '../model/Task';

/**
 * 每日时间轴（需求 二.3）的纯逻辑：筛选某一天的任务并排序、手动调整顺序。
 * 不 import @kit、不用 $r。
 */

/** 任务是否属于这一天的视图：创建于/结束于/预计开始于/截止于该日，任一命中即可 */
export function belongsToDay(task: Task, dayStart: number, dayEnd: number): boolean {
  if (task.createTime >= dayStart && task.createTime < dayEnd) {
    return true;
  }
  if (task.actualEndTime >= dayStart && task.actualEndTime < dayEnd) {
    return true;
  }
  if (task.planStartTime >= dayStart && task.planStartTime < dayEnd) {
    return true;
  }
  if (task.deadline >= dayStart && task.deadline < dayEnd) {
    return true;
  }
  return false;
}

/**
 * 排序：有手动顺序的（sortOrder > 0）优先按它升序；其余按预计开始时间升序（未设的排后），
 * 再按创建时间升序。必须完全确定，同一屏两次渲染才稳定。
 */
export function timelineTasks(all: Task[], dayStart: number, dayEnd: number): Task[] {
  const out: Task[] = [];
  for (const task of all) {
    if (belongsToDay(task, dayStart, dayEnd)) {
      out.push(task);
    }
  }
  out.sort((a: Task, b: Task) => {
    if (a.sortOrder !== b.sortOrder) {
      return a.sortOrder - b.sortOrder;
    }
    if (a.planStartTime !== b.planStartTime) {
      if (a.planStartTime === 0) {
        return 1;
      }
      if (b.planStartTime === 0) {
        return -1;
      }
      return a.planStartTime - b.planStartTime;
    }
    return a.createTime - b.createTime;
  });
  return out;
}

/**
 * 把 index 位置的任务上移（delta = -1）或下移（delta = +1），
 * 并给整个列表重新编号 sortOrder = 1..n（写进每个任务对象，调用方负责持久化）。
 * 越界时原样返回一份新数组。
 */
export function moveTask(tasks: Task[], index: number, delta: number): Task[] {
  const copy: Task[] = [];
  for (const t of tasks) {
    copy.push(t);
  }
  const target: number = index + delta;
  if (index < 0 || index >= copy.length || target < 0 || target >= copy.length) {
    return copy;
  }
  const tmp: Task = copy[index];
  copy[index] = copy[target];
  copy[target] = tmp;
  for (let i = 0; i < copy.length; i++) {
    copy[i].sortOrder = i + 1;
  }
  return copy;
}
