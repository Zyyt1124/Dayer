import { describe, it, expect } from '@ohos/hypium';
import { buildCsv, csvField, csvRow } from '../main/ets/common/ExportBuilder';

export default function exportBuilderTest() {
  describe('ExportBuilder', () => {

    it('csvField_leaves_plain_text_untouched', 0, () => {
      expect(csvField('写周报')).assertEqual('写周报');
      expect(csvField('60')).assertEqual('60');
    });

    it('csvField_quotes_commas_quotes_and_newlines', 0, () => {
      expect(csvField('a,b')).assertEqual('"a,b"');
      expect(csvField('say "hi"')).assertEqual('"say ""hi"""');
      expect(csvField('line1\nline2')).assertEqual('"line1\nline2"');
    });

    it('csvRow_joins_fields_with_commas', 0, () => {
      expect(csvRow(['a', 'b,c', 'd'])).assertEqual('a,"b,c",d');
    });

    it('buildCsv_writes_bom_crlf_and_trailing_newline', 0, () => {
      const text: string = buildCsv(['标题', '状态'], [['甲', '完成'], ['乙', '待开始']]);
      expect(text.charCodeAt(0)).assertEqual(0xFEFF);
      expect(text).assertEqual('\uFEFF标题,状态\r\n甲,完成\r\n乙,待开始\r\n');
    });
  });
}
