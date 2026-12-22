import { BUILTIN_TAG_MAX, BUILTIN_TAG_MIN } from '../model/Tag';

/**
 * 标签相关的纯逻辑（可本地单测）。不 import @kit、不用 $r。
 */

/** 自定义标签名长度上限（字符数） */
export const MAX_TAG_LENGTH: number = 12;

export enum TagNameError {
  OK = 0,
  EMPTY = 1,
  TOO_LONG = 2
}

/** 校验标签名（会先去掉首尾空白） */
export function validateTagName(raw: string): TagNameError {
  const trimmed: string = raw.trim();
  if (trimmed.length === 0) {
    return TagNameError.EMPTY;
  }
  if (trimmed.length > MAX_TAG_LENGTH) {
    return TagNameError.TOO_LONG;
  }
  return TagNameError.OK;
}

/** 多选标签的切换：选中则去掉、未选则加上，结果按 id 升序（稳定的渲染顺序） */
export function toggleTagId(ids: number[], id: number): number[] {
  const next: number[] = [];
  let exists: boolean = false;
  for (const item of ids) {
    if (item === id) {
      exists = true;
    } else {
      next.push(item);
    }
  }
  if (!exists) {
    next.push(id);
  }
  next.sort((a: number, b: number) => a - b);
  return next;
}

/**
 * 从选中的标签 id 里推导任务的主分类 categoryId：
 * 取最小的内置标签 id（1–5）减 1；一个内置标签都没选时退回 WORK(0)。
 * 统计页、参考倍率、复盘建议仍按 category_id 算，这条映射保证它们不用改。
 */
export function primaryCategoryFromTagIds(ids: number[]): number {
  let minBuiltin: number = 0;
  for (const id of ids) {
    if (id >= BUILTIN_TAG_MIN && id <= BUILTIN_TAG_MAX) {
      if (minBuiltin === 0 || id < minBuiltin) {
        minBuiltin = id;
      }
    }
  }
  return minBuiltin > 0 ? minBuiltin - 1 : 0;
}

/** 把一组内置分类 id（0–4）转成它对应的标签 id（1–5） */
export function builtinTagIdOf(categoryId: number): number {
  return categoryId + 1;
}
