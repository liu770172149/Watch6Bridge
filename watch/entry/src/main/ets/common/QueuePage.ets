import { pageTarget } from '../sources/synology/SynologyProtocol';

export interface QueuePageCursor {
  id: string;
  sortKey: string;
  ascending: boolean;
}

/** Only follow a forward cursor for the same source folder. */
export function isNextQueuePage(current: string, next: string): boolean {
  if (current.length === 0 || !next.startsWith('as:page:') || next.length > 1024) { return false; }
  try {
    const from = pageTarget(current);
    const to = pageTarget(next);
    return to.parent.length > 0 && to.parent === from.parent && to.offset > from.offset;
  } catch (error) { return false; }
}
