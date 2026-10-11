import abilityTest from './Ability.test';
import nativeBiasTest from './NativeBias.test';

export default function testsuite() {
  abilityTest();
  // 端侧推理模块与 ArkTS 参考实现的逐位对拍。不在这里登记就等于一条都不跑、**且不会报错**。
  nativeBiasTest();
}
