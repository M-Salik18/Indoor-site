import { NextResponse } from 'next/server';
import { checkInMemoryRateLimit, getClientIp } from '@/lib/rateLimit';
import { requestAndSendGuestOtp } from '@/lib/supabase/bookings';

export async function POST(request: Request) {
  try {
    const ip = getClientIp(request);
    const ipLimit = checkInMemoryRateLimit(`otp-req:${ip}`, 10, 15 * 60 * 1000);
    if (!ipLimit.allowed) {
      return NextResponse.json(
        { error: 'Too many verification requests. Please try again later.' },
        {
          status: 429,
          headers: { 'Retry-After': String(ipLimit.retryAfterSeconds) },
        }
      );
    }

    const body = (await request.json().catch(() => null)) as {
      phone?: unknown;
    } | null;

    const phone = typeof body?.phone === 'string' ? body.phone : '';
    if (!phone.trim()) {
      return NextResponse.json(
        { error: 'Mobile phone number is required.' },
        { status: 400 }
      );
    }

    const configuredSenderId = process.env.SMS_SENDER_ID?.trim();
    if (!configuredSenderId || configuredSenderId !== 'COURTLY') {
      return NextResponse.json(
        {
          error:
            'Customer OTP verification is temporarily unavailable until the approved COURTLY SMS sender ID is configured.',
        },
        { status: 503 }
      );
    }

    const result = await requestAndSendGuestOtp(phone);
    if (!result.success) {
      return NextResponse.json(
        { error: result.error || 'Failed to send verification code.' },
        { status: result.statusCode || 400 }
      );
    }

    return NextResponse.json({
      success: true,
      expiresInSeconds: result.expiresInSeconds ?? 600,
      message: result.message || 'Verification code sent.',
    });
  } catch {
    return NextResponse.json(
      { error: 'Unable to process verification code request.' },
      { status: 500 }
    );
  }
}

