import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import { corsHeaders, jsonResponse } from '../_shared/cors.ts';
import { getClientIp } from '../_shared/ip.ts';

const GENERIC_NOT_FOUND = 'No matching order found';

function normalizePhone(raw: string): string {
  const digits = String(raw || '').replace(/\D/g, '');
  return digits.length >= 10 ? digits.slice(-10) : digits;
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }

  if (req.method !== 'POST') {
    return jsonResponse({ error: 'Method not allowed' }, 405);
  }

  try {
    const supabaseUrl = Deno.env.get('SUPABASE_URL')!;
    const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
    const supabase = createClient(supabaseUrl, serviceRoleKey);
    const clientIp = getClientIp(req);
    const ipRateKey = `track_ip:${clientIp}`;

    const { data: ipLimited, error: ipCheckErr } = await supabase.rpc('is_rate_limited', {
      p_key: ipRateKey,
      p_limit: 10
    });
    // Fail closed if rate-limit RPC errors
    if (ipCheckErr || ipLimited) {
      return jsonResponse({ error: GENERIC_NOT_FOUND }, ipCheckErr ? 503 : 429);
    }

    const body = await req.json();
    const orderRef = String(body?.orderRef || '').trim().toUpperCase();
    const phone = normalizePhone(body?.phone);
    const refRateKey = orderRef ? `track_ref:${orderRef}` : '';

    if (refRateKey) {
      const { data: refLimited, error: refCheckErr } = await supabase.rpc('is_rate_limited', {
        p_key: refRateKey,
        p_limit: 10
      });
      if (refCheckErr || refLimited) {
        return jsonResponse({ error: GENERIC_NOT_FOUND }, refCheckErr ? 503 : 429);
      }
    }

    const recordFailure = async () => {
      const { error: ipFailErr } = await supabase.rpc('check_rate_limit', {
        p_key: ipRateKey,
        p_limit: 10,
        p_window_seconds: 900
      });
      if (refRateKey) {
        await supabase.rpc('check_rate_limit', {
          p_key: refRateKey,
          p_limit: 10,
          p_window_seconds: 3600
        });
      }
      return ipFailErr;
    };

    if (!orderRef || !/^[0-9]{10}$/.test(phone)) {
      await recordFailure();
      return jsonResponse({ error: GENERIC_NOT_FOUND }, 404);
    }

    const { data: order, error } = await supabase
      .from('orders')
      .select(
        'order_ref, status, payment_status, payment_method, subtotal, delivery_fee, total, address, created_at, order_items(product_name, variant_label, qty, unit_price, line_total)'
      )
      .eq('order_ref', orderRef)
      .eq('phone', phone)
      .maybeSingle();

    if (error || !order) {
      await recordFailure();
      return jsonResponse({ error: GENERIC_NOT_FOUND }, error ? 500 : 404);
    }

    // Return only delivery area (landmark / pincode), never full street address
    const addr = (order.address || {}) as {
      landmark?: string;
      pincode?: string;
    };
    const deliveryArea = [addr.landmark, addr.pincode]
      .filter(Boolean)
      .join(', ');

    return jsonResponse({
      order_ref: order.order_ref,
      status: order.status,
      payment_status: order.payment_status,
      payment_method: order.payment_method,
      subtotal: order.subtotal,
      delivery_fee: order.delivery_fee,
      total: order.total,
      delivery_area: deliveryArea || 'Srikakulam',
      created_at: order.created_at,
      items: order.order_items || []
    });
  } catch (err) {
    return jsonResponse(
      { error: GENERIC_NOT_FOUND },
      500
    );
  }
});
