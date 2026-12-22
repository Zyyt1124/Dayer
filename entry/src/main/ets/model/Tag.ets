/**
 * 标签实体。内置五大分类是 id 1–5 的 builtin 行；自定义标签 id ≥ 6。
 *
 * 约定：tagId 1–5 映射到任务主分类 categoryId = tagId − 1。界面显示内置标签时
 * 走 categoryText(id - 1) 资源，不读 name 列（名字列只是数据库里的唯一键与兜底）。
 */
export class Tag {
  id: number = 0;
  name: string = '';
  builtin: boolean = false;
}

/** 内置标签 id 的上下界，供纯逻辑做合法性判断 */
export const BUILTIN_TAG_MIN: number = 1;
export const BUILTIN_TAG_MAX: number = 5;
