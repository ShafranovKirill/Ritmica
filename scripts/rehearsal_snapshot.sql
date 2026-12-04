SELECT 'bookings', id, organization_id, branch_id, customer_id, status, payment_hold, price_minor
FROM bookings ORDER BY id;

SELECT 'charges', id, organization_id, customer_id, status, amount_minor, currency
FROM payment_attempts ORDER BY id;

SELECT 'shares', id, organization_id, attempt_id, booking_id, amount_minor, active
FROM payment_shares ORDER BY id;

SELECT 'decisions', id, share_id, booking_id, status, approved_minor
FROM payment_decisions ORDER BY id;

SELECT 'refunds', id, organization_id, attempt_id, share_id, status, amount_minor
FROM payment_refunds ORDER BY id;

SELECT 'receipts', id, attempt_id, refund_id, status, amount_minor
FROM payment_receipts ORDER BY id;

SELECT 'cash', id, organization_id, attempt_id, refund_id, kind, amount_minor, currency
FROM cash_entries ORDER BY id;
