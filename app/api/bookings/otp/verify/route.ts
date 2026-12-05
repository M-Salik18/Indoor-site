import { NextResponse } from 'next/server';
import { checkInMemoryRateLimit, getClientIp } from '@/lib/rateLimit';
import { verifyGuestOtp } from '@/lib/supabase/bookings';

export async function POST(request: Request) {
  try {
    const ip = getClientIp(request);
    const ipLimit = checkInMemoryRateLimit(`otp-verify:${ip}`, 20, 15 * 60 * 1000);
    if (!ipLimit.allowed) {
      return NextResponse.json(
        { error: 'Too many verification attempts. Please try again later.' },
        {
          status: 429,
          headers: { 'Retry-After': String(ipLimit.retryAfterSeconds) },
        }
      );
    }

    const body = (await request.json().catch(() => null)) as {
      phone?: unknown;
      otpCode?: unknown;
    } | null;

    const phone = typeof body?.phone === 'string' ? body.phone : '';
    const otpCode = typeof body?.otpCode === 'string' ? body.otpCode : '';

    if (!phone.trim() || !otpCode.trim()) {
      return NextResponse.json(
        { error: 'Phone number and 6-digit verification code are required.' },
        { status: 400 }
      );
    }

    const result = await verifyGuestOtp(phone, otpCode);
    if (!result.success) {
      return NextResponse.json(
        {
          success: false,
          error: result.error || 'Invalid or expired verification code.',
          attemptsRemaining: result.attemptsRemaining,
        },
        { status: 400 }
      );
    }

    return NextResponse.json({
      success: true,
      verificationToken: result.verificationToken,
      message: result.message,
    });
  } catch {
    return NextResponse.json(
      { error: 'Unable to verify code.' },
      { status: 500 }
    );
  }
}

