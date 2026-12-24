// IMSI -> ICCID derivation for this operator's cards.
//
// Verified against three real pairs:
//   637900000824160 -> 89252637900008241609
//   637900001141004 -> 89252637900011410043
//   637900001058181 -> 89252637900010581810
//
// Rule: ICCID = 892526379 + IMSI.slice(5) + Luhn(payload)
// It only holds for 15-digit IMSIs starting 63790; anything else returns null so
// the caller never pairs a card on a guess.

export const ICCID_PREFIX = '892526379';
export const IMSI_PREFIX = '63790';
export const IMSI_LENGTH = 15;
export const ICCID_LENGTH = 20;
export const ICCID_START = '89';

/** The Luhn check digit for a payload (the digit that completes a valid ICCID). */
export function luhnDigit(payload) {
  let sum = 0;
  let double = true;
  for (let i = payload.length - 1; i >= 0; i -= 1) {
    let digit = Number(payload[i]);
    if (double) {
      digit *= 2;
      if (digit > 9) digit -= 9;
    }
    sum += digit;
    double = !double;
  }
  return (10 - (sum % 10)) % 10;
}

/** True when a 20-digit ICCID starting 89 passes the Luhn check. */
export function isIccidValid(iccid) {
  const value = String(iccid ?? '').replace(/\D/g, '');
  if (value.length !== ICCID_LENGTH || !value.startsWith('89')) return false;
  return luhnDigit(value.slice(0, ICCID_LENGTH - 1)) === Number(value[ICCID_LENGTH - 1]);
}

/** Derives the ICCID for an IMSI, or null when the rule does not apply. */
export function deriveIccid(imsi) {
  const value = String(imsi ?? '').replace(/\D/g, '');
  if (value.length !== IMSI_LENGTH || !value.startsWith(IMSI_PREFIX)) return null;
  const payload = ICCID_PREFIX + value.slice(5);
  return payload + luhnDigit(payload);
}

/** Derives a pair, or null when either side is unusable. */
export function derivePair(imsi) {
  const iccid = deriveIccid(imsi);
  return iccid ? { imsi: String(imsi).replace(/\D/g, ''), iccid } : null;
}

/** One rule for every reader: 20 digits, starting 89, valid Luhn digit. IMSI stays 15 digits. */
export const IMSI_RE = /^\d{15}$/;
export const ICCID_RE = /^\d{20}$/;

export const isImsi = (value) => IMSI_RE.test(String(value ?? '').trim());
export const isIccid = (value) => {
  const text = String(value ?? '').trim();
  return ICCID_RE.test(text) && text.startsWith('89') && isIccidValid(text);
};

/** Why a value cannot be a card, in words; empty when it is fine. */
export function identifierProblem(value) {
  const text = String(value ?? '').trim();
  if (!text) return 'empty';
  if (!/^\d+$/.test(text)) return 'not a number';
  if (isIccid(text)) return '';
  if (isImsi(text)) return '';
  return `${text.length} digits — not a 20-digit ICCID starting 89 with a valid check digit, or a 15-digit IMSI`;
}
