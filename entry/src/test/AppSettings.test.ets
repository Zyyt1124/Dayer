import { describe, it, expect } from '@ohos/hypium';
import {
  parseBool,
  parseIntOrDefault,
  passcodeDigest,
  pickFromList,
  REMINDER_LEAD_OPTIONS,
  THEME_OPTIONS,
  THEME_SYSTEM
} from '../main/ets/common/AppSettings';

export default function appSettingsTest() {
  describe('AppSettings', () => {

    it('parseIntOrDefault_handles_empty_garbage_and_numbers', 0, () => {
      expect(parseIntOrDefault('', 30)).assertEqual(30);
      expect(parseIntOrDefault('abc', 30)).assertEqual(30);
      expect(parseIntOrDefault('45', 30)).assertEqual(45);
      expect(parseIntOrDefault('-1', 0)).assertEqual(-1);
      expect(parseIntOrDefault('0', 30)).assertEqual(0);
    });

    it('parseBool_only_accepts_known_tokens', 0, () => {
      expect(parseBool('1', false)).assertTrue();
      expect(parseBool('true', false)).assertTrue();
      expect(parseBool('0', true)).assertFalse();
      expect(parseBool('false', true)).assertFalse();
      expect(parseBool('', true)).assertTrue();
      expect(parseBool('yes', false)).assertFalse();
    });

    it('pickFromList_rejects_values_not_in_options', 0, () => {
      expect(pickFromList('dark', THEME_OPTIONS, THEME_SYSTEM)).assertEqual('dark');
      expect(pickFromList('neon', THEME_OPTIONS, THEME_SYSTEM)).assertEqual(THEME_SYSTEM);
      expect(pickFromList(10, REMINDER_LEAD_OPTIONS, 5)).assertEqual(10);
      expect(pickFromList(7, REMINDER_LEAD_OPTIONS, 5)).assertEqual(5);
    });

    it('passcodeDigest_is_deterministic_and_different_for_different_input', 0, () => {
      const a: string = passcodeDigest('123456');
      expect(a.length).assertEqual(8);
      expect(passcodeDigest('123456')).assertEqual(a);
      expect(passcodeDigest('123457') === a).assertFalse();
      expect(passcodeDigest('')).assertEqual('811c9dc5');
    });
  });
}
