import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { formatUuidV4FromBytes } from '../protocol/Uuid';

export function generateUuidV4(): string {
  const random = cryptoFramework.createRandom();
  const blob = random.generateRandomSync(16);
  return formatUuidV4FromBytes(blob.data);
}
