/**
 * Courtly Platform — Sri Lankan SMS Gateway Dispatcher
 * 
 * Supports production integration with Sri Lankan telecom SMS gateways:
 * - Notify.lk
 * - Dialog Business SMS
 * - Mobitel mSMS
 * 
 * Separates server-side dispatch from client verification.
 */

export interface SmsDispatchPayload {
  recipientPhone: string;
  message: string;
  senderId?: string;
}

export type SmsDeliveryStatus =
  | 'accepted'
  | 'rejected'
  | 'http_error'
  | 'timeout_uncertain'
  | 'config_error'
  | 'validation_error';

export interface SmsDispatchResult {
  success: boolean;
  status: SmsDeliveryStatus;
  messageId?: string;
  provider: string;
  error?: string;
}

/**
 * Normalizes Sri Lankan phone numbers to E.164 format (+94XXXXXXXXX)
 */
export function normalizeSriLankanPhone(rawPhone: string): string {
  const digits = rawPhone.replace(/\D/g, '');
  if (digits.startsWith('94') && digits.length === 11) {
    return `+${digits}`;
  }
  if (digits.startsWith('0') && digits.length === 10) {
    return `+94${digits.slice(1)}`;
  }
  if (digits.length === 9) {
    return `+94${digits}`;
  }
  return rawPhone.trim();
}

/**
 * Validates Sri Lankan mobile phone number patterns
 */
export function isValidSriLankanMobile(phone: string): boolean {
  const normalized = normalizeSriLankanPhone(phone);
  // Valid mobile prefixes: 070, 071, 072, 074, 075, 076, 077, 078
  return /^\+947[01245678]\d{7}$/.test(normalized);
}

const NOTIFYLK_SEND_URL = 'https://app.notify.lk/api/v1/send';
const SMS_REQUEST_TIMEOUT_MS = 10000;

/**
 * Dispatches an SMS verification message via the Notify.lk SMS API v1.
 * Fails closed when server-side gateway credentials are not configured and
 * distinguishes definitive rejections/HTTP errors from uncertain timeouts.
 */
export async function sendSmsNotification(payload: SmsDispatchPayload): Promise<SmsDispatchResult> {
  const normalizedPhone = normalizeSriLankanPhone(payload.recipientPhone);

  if (!isValidSriLankanMobile(normalizedPhone)) {
    return {
      success: false,
      status: 'validation_error',
      provider: 'none',
      error: 'Invalid Sri Lankan mobile phone number format.',
    };
  }

  const apiKey = process.env.SMS_GATEWAY_API_KEY?.trim();
  const apiUserId = process.env.SMS_GATEWAY_USER_ID?.trim();
  const senderId = payload.senderId || process.env.SMS_SENDER_ID?.trim() || 'Courtly';

  if (!apiKey || !apiUserId) {
    return {
      success: false,
      status: 'config_error',
      provider: 'notifylk',
      error: 'SMS gateway is not configured on the server (missing SMS_GATEWAY_API_KEY or SMS_GATEWAY_USER_ID).',
    };
  }

  const controller = new AbortController();
  const timeoutId = setTimeout(() => controller.abort(), SMS_REQUEST_TIMEOUT_MS);

  try {
    const notifyRecipient = normalizedPhone.replace(/^\+/, '');
    const formParams = new URLSearchParams({
      user_id: apiUserId,
      api_key: apiKey,
      sender_id: senderId,
      to: notifyRecipient,
      message: payload.message,
    });

    const response = await fetch(NOTIFYLK_SEND_URL, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/x-www-form-urlencoded',
      },
      body: formParams.toString(),
      signal: controller.signal,
    });

    if (!response.ok) {
      return {
        success: false,
        status: 'http_error',
        provider: 'notifylk',
        error: `SMS gateway returned HTTP ${response.status}.`,
      };
    }

    const responseJson = (await response.json().catch(() => null)) as {
      status?: unknown;
      data?: unknown;
      message?: unknown;
    } | null;

    if (
      !responseJson ||
      typeof responseJson !== 'object' ||
      responseJson.status !== 'success' ||
      responseJson.data !== 'Sent'
    ) {
      const providerMessage =
        typeof responseJson?.message === 'string' && responseJson.message.trim()
          ? responseJson.message.trim()
          : 'SMS gateway rejected the dispatch request.';
      return {
        success: false,
        status: 'rejected',
        provider: 'notifylk',
        error: providerMessage,
      };
    }

    return {
      success: true,
      status: 'accepted',
      provider: 'notifylk',
    };
  } catch {
    return {
      success: false,
      status: 'timeout_uncertain',
      provider: 'notifylk',
      error: 'SMS gateway request timed out or encountered a network error.',
    };
  } finally {
    clearTimeout(timeoutId);
  }
}
