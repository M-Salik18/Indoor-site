import fs from 'node:fs';
import path from 'node:path';

const NOTIFYLK_SEND_URL = 'https://app.notify.lk/api/v1/send';
const REQUIRED_TEST_SENDER_ID = 'NotifyDEMO';
const FIXED_MESSAGE =
  'Courtly SMS integration test. Your Notify.lk connection is working.';
const REQUEST_TIMEOUT_MS = 10000;

function loadEnvLocal(filePath: string): Record<string, string> {
  if (!fs.existsSync(filePath)) {
    return {};
  }

  const parsed: Record<string, string> = {};
  const lines = fs.readFileSync(filePath, 'utf8').split(/\r?\n/);

  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line || line.startsWith('#')) continue;

    const eqIndex = line.indexOf('=');
    if (eqIndex <= 0) continue;

    const key = line.slice(0, eqIndex).trim();
    let value = line.slice(eqIndex + 1).trim();

    if (
      (value.startsWith('"') && value.endsWith('"')) ||
      (value.startsWith("'") && value.endsWith("'"))
    ) {
      value = value.slice(1, -1);
    }

    parsed[key] = value;
  }

  return parsed;
}

function normalizeSriLankanPhone(rawPhone: string): string {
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

function isValidSriLankanMobile(phone: string): boolean {
  const normalized = normalizeSriLankanPhone(phone);
  return /^\+947[01245678]\d{7}$/.test(normalized);
}

async function main(): Promise<void> {
  const envPath = path.resolve(process.cwd(), '.env.local');
  const envLocal = loadEnvLocal(envPath);

  const userId = (envLocal.SMS_GATEWAY_USER_ID || '').trim();
  const apiKey = (envLocal.SMS_GATEWAY_API_KEY || '').trim();
  const senderId = (envLocal.SMS_SENDER_ID || '').trim();
  const testRecipient = (process.env.TEST_SMS_TO || '').trim();

  if (!fs.existsSync(envPath)) {
    console.error('ERROR: .env.local not found in project root.');
    process.exit(1);
  }

  if (!userId || !apiKey) {
    console.error(
      'ERROR: Missing SMS_GATEWAY_USER_ID or SMS_GATEWAY_API_KEY in .env.local.'
    );
    process.exit(1);
  }

  if (senderId !== REQUIRED_TEST_SENDER_ID) {
    console.error(
      `ERROR: SMS_SENDER_ID in .env.local must be set to "${REQUIRED_TEST_SENDER_ID}". This local test is restricted to ${REQUIRED_TEST_SENDER_ID}.`
    );
    process.exit(1);
  }

  if (!testRecipient) {
    console.error(
      'ERROR: Missing TEST_SMS_TO environment variable (e.g., TEST_SMS_TO="0771234567").'
    );
    process.exit(1);
  }

  const normalizedPhone = normalizeSriLankanPhone(testRecipient);
  if (!isValidSriLankanMobile(normalizedPhone)) {
    console.error(
      'ERROR: TEST_SMS_TO must be a valid Sri Lankan mobile number (e.g., 0771234567 or +94771234567).'
    );
    process.exit(1);
  }

  const notifyRecipient = normalizedPhone.replace(/^\+/, '');
  const controller = new AbortController();
  const timeoutId = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS);

  console.info(
    `Sending Notify.lk test SMS to ${normalizedPhone} using sender "${senderId}"...`
  );

  try {
    const formParams = new URLSearchParams({
      user_id: userId,
      api_key: apiKey,
      sender_id: senderId,
      to: notifyRecipient,
      message: FIXED_MESSAGE,
    });

    const response = await fetch(NOTIFYLK_SEND_URL, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/x-www-form-urlencoded',
      },
      body: formParams.toString(),
      signal: controller.signal,
    });

    const responseJson = (await response.json().catch(() => null)) as {
      status?: unknown;
      data?: unknown;
      message?: unknown;
    } | null;

    if (!response.ok) {
      console.error(`FAILURE: Notify.lk returned HTTP ${response.status}.`);
      if (typeof responseJson?.message === 'string' && responseJson.message.trim()) {
        console.error(`Provider message: ${responseJson.message.trim()}`);
      }
      process.exit(1);
    }

    if (
      responseJson &&
      typeof responseJson === 'object' &&
      responseJson.status === 'success' &&
      responseJson.data === 'Sent'
    ) {
      console.info(
        `SUCCESS: Notify.lk accepted the test SMS (status=${String(responseJson.status)}, data=${String(responseJson.data)}).`
      );
      return;
    }

    console.error('FAILURE: Notify.lk did not confirm delivery.');
    console.error(
      `Provider status: ${typeof responseJson?.status === 'string' ? responseJson.status : 'unknown'}, message: ${typeof responseJson?.message === 'string' ? responseJson.message : 'none'}`
    );
    process.exit(1);
  } catch (err: unknown) {
    const reason =
      err instanceof Error && err.name === 'AbortError'
        ? 'Request timed out after 10 seconds.'
        : 'Network error communicating with Notify.lk.';
    console.error(`FAILURE: ${reason}`);
    process.exit(1);
  } finally {
    clearTimeout(timeoutId);
  }
}

void main();

