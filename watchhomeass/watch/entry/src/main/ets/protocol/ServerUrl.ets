/**
 * Strict gateway HTTPS URL validator and normalizer.
 * Accepts only https://host or https://host:port (domain, IPv4, or bracketed IPv6).
 * Rejects http://, userinfo@, paths, queries, fragments, and whitespace.
 */

function hasControlChars(value: string): boolean {
  for (let i: number = 0; i < value.length; i++) {
    const code: number = value.charCodeAt(i);
    if (code < 0x20 || code === 0x7f) {
      return true;
    }
  }
  return false;
}

function hasDisallowedChars(value: string): boolean {
  for (let i: number = 0; i < value.length; i++) {
    const code: number = value.charCodeAt(i);
    if (code <= 0x20 || code === 0x7f) {
      return true;
    }
  }
  return false;
}

function parsePort(rawPort: string): string {
  if (!/^[1-9][0-9]{0,4}$/.test(rawPort)) {
    throw new Error('端口无效，需为 1-65535');
  }
  const num: number = Number(rawPort);
  if (!Number.isInteger(num) || num < 1 || num > 65535) {
    throw new Error('端口无效，需为 1-65535');
  }
  return `${num}`;
}

function isValidIpv6Literal(inner: string): boolean {
  if (inner.length < 2 || inner.length > 45) {
    return false;
  }
  if (!/^[0-9a-fA-F:]+$/.test(inner)) {
    return false;
  }
  if (inner.indexOf(':') < 0 || inner.indexOf(':::') >= 0) {
    return false;
  }
  const doubleColonParts: string[] = inner.split('::');
  if (doubleColonParts.length > 2) {
    return false;
  }
  let count: number = 0;
  for (const side of doubleColonParts) {
    if (side.length === 0) { continue; }
    for (const group of side.split(':')) {
      if (group.length === 0 || group.length > 4) { return false; }
      count += 1;
    }
  }
  return doubleColonParts.length === 2 ? count < 8 : count === 8;
}

function isValidHost(host: string): boolean {
  if (host.length === 0 || host.length > 253) {
    return false;
  }
  if (host.startsWith('.') || host.endsWith('.') || host.indexOf('..') >= 0) {
    return false;
  }
  const labels: string[] = host.split('.');
  for (let i: number = 0; i < labels.length; i++) {
    const label: string = labels[i];
    if (label.length === 0 || label.length > 63) {
      return false;
    }
    if (label.startsWith('-') || label.endsWith('-')) {
      return false;
    }
    if (!/^[a-zA-Z0-9-]+$/.test(label)) {
      return false;
    }
  }
  return true;
}

export function normalizeServerUrl(raw: string): string {
  if (hasControlChars(raw)) {
    throw new Error('网关地址不能包含换行或控制字符');
  }
  const trimmed: string = raw.trim();
  if (trimmed.length === 0) {
    throw new Error('请输入 HTTPS 网关地址');
  }
  if (hasDisallowedChars(trimmed)) {
    throw new Error('网关地址不能包含空白或控制字符');
  }
  const lowerPrefix: string = trimmed.slice(0, 8).toLowerCase();
  if (lowerPrefix !== 'https://') {
    throw new Error('仅支持 https:// 开头的公网地址');
  }
  const authority: string = trimmed.slice(8);
  if (authority.length === 0) {
    throw new Error('请填写完整网关域名或地址');
  }
  if (
    authority.indexOf('@') >= 0 ||
    authority.indexOf('/') >= 0 ||
    authority.indexOf('?') >= 0 ||
    authority.indexOf('#') >= 0 ||
    authority.indexOf('\\') >= 0
  ) {
    throw new Error('地址仅允许 https://主机[:端口]，禁止凭据、路径或参数');
  }

  let normalizedHost: string = '';
  let portStr: string = '';

  if (authority.startsWith('[')) {
    const closeIdx: number = authority.indexOf(']');
    if (closeIdx < 0) {
      throw new Error('IPv6 地址缺少右括号');
    }
    const inner: string = authority.slice(1, closeIdx);
    if (!isValidIpv6Literal(inner)) {
      throw new Error('IPv6 地址格式无效');
    }
    normalizedHost = `[${inner.toLowerCase()}]`;
    const rest: string = authority.slice(closeIdx + 1);
    if (rest.length > 0) {
      if (!rest.startsWith(':')) {
        throw new Error('端口格式无效');
      }
      portStr = parsePort(rest.slice(1));
    }
  } else {
    const firstColon: number = authority.indexOf(':');
    const lastColon: number = authority.lastIndexOf(':');
    if (firstColon !== lastColon) {
      throw new Error('主机或端口格式无效');
    }
    const hostPart: string = firstColon >= 0 ? authority.slice(0, firstColon) : authority;
    if (!isValidHost(hostPart)) {
      throw new Error('主机名格式无效');
    }
    normalizedHost = hostPart.toLowerCase();
    if (firstColon >= 0) {
      portStr = parsePort(authority.slice(firstColon + 1));
    }
  }

  return portStr.length > 0 ? `https://${normalizedHost}:${portStr}` : `https://${normalizedHost}`;
}

export function maskServerUrl(url: string): string {
  const trimmed: string = url.trim();
  if (trimmed.length === 0) {
    return '未配置';
  }
  if (trimmed.toLowerCase().startsWith('https://')) {
    return trimmed.slice(8);
  }
  return trimmed;
}
