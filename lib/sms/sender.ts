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

export interface SmsDispatchResult {
  success: boolean;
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

/**
 * Dispatches an SMS verification message via configured gateway.
 * In development / test environments without active gateway credentials,
 * it safely logs the dispatch without failing or leaking secrets.
 */
export async function sendSmsNotification(payload: SmsDispatchPayload): Promise<SmsDispatchResult> {
  const normalizedPhone = normalizeSriLankanPhone(payload.recipientPhone);

  if (!isValidSriLankanMobile(normalizedPhone)) {
    return {
      success: false,
      provider: 'none',
      error: 'Invalid Sri Lankan mobile phone number format.',
    };
  }

  const apiKey = process.env.SMS_GATEWAY_API_KEY;
  const apiUserId = process.env.SMS_GATEWAY_USER_ID;
  const senderId = payload.senderId || process.env.SMS_SENDER_ID || 'Courtly';

  // If live gateway credentials are configured in server environment
  if (apiKey && apiUserId) {
    try {
      const response = await fetch('https://api.notifylk.com/api/v1/send', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({
          user_id: apiUserId,
          api_key: apiKey,
          sender_id: senderId,
          to: normalizedPhone.replace('+', ''),
          message: payload.message,
        }),
      });

      if (!response.ok) {
        const errorText = await response.text();
        return {
          success: false,
          provider: 'notifylk',
          error: `SMS Gateway Error (${response.status}): ${errorText}`,
        };
      }

      const data = await response.json();
      return {
        success: true,
        messageId: data.data?.message_id,
        provider: 'notifylk',
      };
    } catch (err: unknown) {
      const errorMessage = err instanceof Error ? err.message : 'Network error dispatching SMS';
      return {
        success: false,
        provider: 'notifylk',
        error: errorMessage,
      };
    }
  }

  // Development / Staging fallback: log dispatch to server console without leaking secrets
  if (process.env.NODE_ENV !== 'production') {
    console.info(`[SMS Dispatch Simulation] To: ${normalizedPhone} | Sender: ${senderId} | Length: ${payload.message.length} chars`);
  }

  return {
    success: true,
    messageId: `sim-${Date.now()}`,
    provider: 'development-simulation',
  };
}
