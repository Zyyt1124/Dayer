import { describe, it, expect } from '@ohos/hypium';
import {
  builtinTagIdOf,
  MAX_TAG_LENGTH,
  primaryCategoryFromTagIds,
  TagNameError,
  toggleTagId,
  validateTagName
} from '../main/ets/common/TagRules';

export default function tagRulesTest() {
  describe('TagRules', () => {

    it('toggleTagId_adds_removes_and_keeps_ascending_order', 0, () => {
      let ids: number[] = [];
      ids = toggleTagId(ids, 7);
      ids = toggleTagId(ids, 2);
      expect(ids.length).assertEqual(2);
      expect(ids[0]).assertEqual(2);
      expect(ids[1]).assertEqual(7);

      ids = toggleTagId(ids, 2);
      expect(ids.length).assertEqual(1);
      expect(ids[0]).assertEqual(7);
    });

    it('toggleTagId_does_not_mutate_the_input_array', 0, () => {
      const source: number[] = [1, 2];
      const next: number[] = toggleTagId(source, 3);
      expect(source.length).assertEqual(2);
      expect(next.length).assertEqual(3);
    });

    it('primaryCategoryFromTagIds_uses_the_smallest_builtin_tag', 0, () => {
      // 内置 id 3=生活(id-1=2)、5=健身(4)；取最小 → 2
      expect(primaryCategoryFromTagIds([9, 5, 3])).assertEqual(2);
      expect(primaryCategoryFromTagIds([1])).assertEqual(0);
      expect(primaryCategoryFromTagIds([5])).assertEqual(4);
    });

    it('primaryCategoryFromTagIds_falls_back_to_work_with_only_custom_tags', 0, () => {
      expect(primaryCategoryFromTagIds([])).assertEqual(0);
      expect(primaryCategoryFromTagIds([6, 7, 100])).assertEqual(0);
    });

    it('validateTagName_rejects_empty_and_too_long', 0, () => {
      expect(validateTagName('')).assertEqual(TagNameError.EMPTY);
      expect(validateTagName('   ')).assertEqual(TagNameError.EMPTY);
      expect(validateTagName('考研')).assertEqual(TagNameError.OK);
      expect(validateTagName(' 考研 ')).assertEqual(TagNameError.OK);

      let longName: string = '';
      for (let i = 0; i < MAX_TAG_LENGTH; i++) {
        longName += '标';
      }
      expect(validateTagName(longName)).assertEqual(TagNameError.OK);
      expect(validateTagName(longName + '一')).assertEqual(TagNameError.TOO_LONG);
    });

    it('builtinTagIdOf_maps_category_zero_to_tag_one', 0, () => {
      expect(builtinTagIdOf(0)).assertEqual(1);
      expect(builtinTagIdOf(4)).assertEqual(5);
    });
  });
}
