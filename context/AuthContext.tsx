'use client';

import React, { createContext, useContext, useState, useEffect, useCallback, useRef, ReactNode } from 'react';
import type { User } from '@supabase/supabase-js';
import { createClient } from '@/lib/supabase/client';
import type { DemoRole } from '@/types';

export interface AuthProfile {
  id: string;
  fullName: string;
  phone: string | null;
  role: DemoRole;
  venueId: string | null;
}

interface AuthContextType {
  user: User | null;
  profile: AuthProfile | null;
  isLoading: boolean;
  refreshProfile: () => Promise<AuthProfile | null>;
  signOut: () => Promise<void>;
}

const AuthContext = createContext<AuthContextType | undefined>(undefined);

export function AuthProvider({ children }: { children: ReactNode }) {
  const [user, setUser] = useState<User | null>(null);
  const [profile, setProfile] = useState<AuthProfile | null>(null);
  const [isLoading, setIsLoading] = useState<boolean>(true);
  const requestIdRef = useRef<number>(0);
  const activeUserIdRef = useRef<string | null>(null);

  const loadUserAndProfile = useCallback(async (): Promise<AuthProfile | null> => {
    const requestId = ++requestIdRef.current;
    const supabase = createClient();
    const { data: { user: authUser }, error: userError } = await supabase.auth.getUser();

    if (requestId !== requestIdRef.current) {
      return null;
    }

    if (userError || !authUser) {
      activeUserIdRef.current = null;
      setUser(null);
      setProfile(null);
      setIsLoading(false);
      return null;
    }

    if (activeUserIdRef.current !== authUser.id) {
      activeUserIdRef.current = authUser.id;
      setProfile(null);
    }
    setUser(authUser);

    const { data: profileRow, error: profileError } = await supabase
      .from('profiles')
      .select('id, full_name, phone, role, venue_id')
      .eq('id', authUser.id)
      .maybeSingle<{
        id: string;
        full_name: string | null;
        phone: string | null;
        role: string;
        venue_id: string | null;
      }>();

    if (requestId !== requestIdRef.current) {
      return null;
    }

    if (profileError || !profileRow) {
      setProfile(null);
      setIsLoading(false);
      return null;
    }

    const mapped: AuthProfile = {
      id: String(profileRow.id),
      fullName: String(profileRow.full_name || 'Courtly User'),
      phone: profileRow.phone ? String(profileRow.phone) : null,
      role: (profileRow.role as DemoRole) || 'customer',
      venueId: profileRow.venue_id ? String(profileRow.venue_id) : null,
    };

    setProfile(mapped);
    setIsLoading(false);
    return mapped;
  }, []);

  useEffect(() => {
    const supabase = createClient();
    void loadUserAndProfile();

    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, session) => {
      if (!session?.user) {
        requestIdRef.current += 1;
        activeUserIdRef.current = null;
        setUser(null);
        setProfile(null);
        setIsLoading(false);
        return;
      }

      if (activeUserIdRef.current !== session.user.id) {
        activeUserIdRef.current = session.user.id;
        setUser(null);
        setProfile(null);
        setIsLoading(true);
      }

      void loadUserAndProfile();
    });

    return () => {
      subscription.unsubscribe();
    };
  }, [loadUserAndProfile]);

  const signOut = useCallback(async () => {
    requestIdRef.current += 1;
    activeUserIdRef.current = null;
    const supabase = createClient();
    await supabase.auth.signOut();
    setUser(null);
    setProfile(null);
    setIsLoading(false);
  }, []);

  return (
    <AuthContext.Provider
      value={{
        user,
        profile,
        isLoading,
        refreshProfile: loadUserAndProfile,
        signOut,
      }}
    >
      {children}
    </AuthContext.Provider>
  );
}

export function useAuth() {
  const ctx = useContext(AuthContext);
  if (!ctx) {
    throw new Error('useAuth must be used within an AuthProvider');
  }
  return ctx;
}
