/**
 * CSV 导出（需求 四.3 的「导出 Excel 报表」以 CSV 实现，Excel 可直接打开）。
 * 纯文本拼装，不 import @kit、不用 $r —— 表头与枚举文案由页面从资源解析后传入。
 */

/** 单个字段的 CSV 转义：含逗号/双引号/换行时整格加引号，内部双引号翻倍 */
export function csvField(value: string): string {
  let needQuote: boolean = false;
  if (value.indexOf(',') >= 0 || value.indexOf('"') >= 0
    || value.indexOf('\n') >= 0 || value.indexOf('\r') >= 0) {
    needQuote = true;
  }
  if (!needQuote) {
    return value;
  }
  let escaped: string = '';
  for (let i = 0; i < value.length; i++) {
    const ch: string = value.charAt(i);
    escaped += ch === '"' ? '""' : ch;
  }
  return '"' + escaped + '"';
}

export function csvRow(fields: string[]): string {
  const out: string[] = [];
  for (const field of fields) {
    out.push(csvField(field));
  }
  return out.join(',');
}

/**
 * 拼整张表。行分隔用 CRLF（Excel 对 CSV 最稳的换行），并在末尾补一个换行；
 * 开头加 UTF-8 BOM，否则 Windows 版 Excel 直接双击会把中文显示成乱码。
 */
export function buildCsv(header: string[], rows: string[][]): string {
  const lines: string[] = [];
  lines.push(csvRow(header));
  for (const row of rows) {
    lines.push(csvRow(row));
  }
  return '\uFEFF' + lines.join('\r\n') + '\r\n';
}
