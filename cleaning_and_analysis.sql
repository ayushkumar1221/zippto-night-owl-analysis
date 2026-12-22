-- Q1: Total delivered orders after cleaning (all 16 weeks)
-- Expected Answer: 316,981
SELECT COUNT(*) AS delivered_orders
FROM clean_orders;

-- Q2: Net GMV (GMV minus refunds) by city since launch, ranked
-- Expected Answer: 1. Bengaluru (32,123,771.74), 2. Mumbai (29,164,027.49), 3. Gurugram (17,017,372.66), 4. Hyderabad (16,815,852.52)
SELECT
    o.city,
    ROUND(SUM(o.gmv - COALESCE(r.refunded_gmv, 0)), 2) AS net_gmv,
    RANK() OVER (ORDER BY SUM(o.gmv - COALESCE(r.refunded_gmv, 0)) DESC) AS city_rank
FROM clean_orders o
LEFT JOIN clean_refunds r ON o.order_id = r.base_order_id
WHERE o.since_launch = TRUE
GROUP BY o.city
ORDER BY city_rank;

-- Q3: Share of orders since launch that are night orders (%)
-- Expected Answer: 16.89%
SELECT
    ROUND(100.0 * SUM(CASE WHEN is_night THEN 1 ELSE 0 END) / COUNT(*), 2) AS night_order_share_pct
FROM clean_orders
WHERE since_launch = TRUE;

-- Q4: Average Order Value (GMV) of night vs day orders since launch
-- Expected Answer: Day = ₹575.30, Night = ₹475.08
SELECT
    CASE WHEN is_night THEN 'Night' ELSE 'Day' END AS period,
    ROUND(AVG(gmv), 2) AS avg_order_value
FROM clean_orders
WHERE since_launch = TRUE
GROUP BY is_night;

-- Q5: On-time % (delivered within promised minutes) for night vs day since launch
-- Expected Answer: Day = 66.58%, Night = 80.31%
SELECT
    CASE WHEN is_night THEN 'Night' ELSE 'Day' END AS period,
    ROUND(100.0 * AVG(CASE WHEN delivered_minutes <= promised_minutes THEN 1 ELSE 0 END), 2) AS on_time_pct
FROM clean_orders
WHERE since_launch = TRUE
GROUP BY is_night;

-- Q6: Contribution margin per order for night vs day since launch
-- (8 weeks = 56 nights, 16 night-enabled stores, ₹2,300/store/night)
-- Expected Answer: Day = ₹97.17, Night = -₹21.52
WITH order_cm AS (
    SELECT
        o.order_id,
        o.is_night,
        (0.22 * (o.gmv - o.discount) + o.delivery_fee) - c.rider_cost_per_order - 7.0 AS var_cm
    FROM clean_orders o
    JOIN cost_rider_by_hour c ON o.order_hour = c.hour
    WHERE o.since_launch = TRUE
),
night_store_cost AS (
    SELECT
        (SELECT COUNT(*) FROM stores WHERE night_enabled = TRUE)
        * (SELECT COUNT(DISTINCT DATE(created_at_ist)) FROM clean_orders WHERE since_launch = TRUE AND is_night = TRUE)
        * 2300.0 AS total_store_cost
)
SELECT
    CASE WHEN is_night THEN 'Night' ELSE 'Day' END AS period,
    ROUND(
        (SUM(var_cm) - CASE WHEN is_night THEN (SELECT total_store_cost FROM night_store_cost) ELSE 0 END)
        / COUNT(*),
        2
    ) AS contribution_margin_per_order
FROM order_cm
GROUP BY is_night;

-- Q7: Which city has the most negative contribution margin per night order?
-- Expected Answer: Hyderabad (-₹52.14)  [Gurugram: -₹50.65, Mumbai: -₹9.41, Bengaluru: -₹1.77]
WITH night_orders AS (
    SELECT
        o.city,
        (0.22 * (o.gmv - o.discount) + o.delivery_fee) - c.rider_cost_per_order - 7.0 AS var_cm
    FROM clean_orders o
    JOIN cost_rider_by_hour c ON o.order_hour = c.hour
    WHERE o.since_launch = TRUE AND o.is_night = TRUE
),
city_store_cost AS (
    SELECT
        city,
        COUNT(*) * 56 * 2300.0 AS total_store_cost
    FROM stores
    WHERE night_enabled = TRUE
    GROUP BY city
)
SELECT
    n.city,
    ROUND((SUM(n.var_cm) - s.total_store_cost) / COUNT(*), 2) AS night_cm_per_order
FROM night_orders n
JOIN city_store_cost s ON n.city = s.city
GROUP BY n.city, s.total_store_cost
ORDER BY night_cm_per_order ASC;

-- Q8: Night repeat rate (% of night customers with 2+ night orders since launch)
-- Expected Answer: 85.72%
WITH cust_night AS (
    SELECT customer_id, COUNT(*) AS night_orders
    FROM clean_orders
    WHERE since_launch = TRUE AND is_night = TRUE
    GROUP BY customer_id
)
SELECT
    ROUND(100.0 * SUM(CASE WHEN night_orders >= 2 THEN 1 ELSE 0 END) / COUNT(*), 2) AS night_repeat_rate_pct
FROM cust_night;

-- Q9: Refund rate (refunded GMV as % of GMV) for night vs day since launch
-- Expected Answer: Day = 1.81%, Night = 2.72%
SELECT
    CASE WHEN o.is_night THEN 'Night' ELSE 'Day' END AS period,
    ROUND(100.0 * SUM(COALESCE(r.refunded_gmv, 0)) / SUM(o.gmv), 2) AS refund_rate_pct
FROM clean_orders o
LEFT JOIN clean_refunds r ON o.order_id = r.base_order_id
WHERE o.since_launch = TRUE
GROUP BY o.is_night;

-- Q10: How many duplicate order rows did you remove?
-- Expected Answer: 3,702
SELECT COUNT(*) - COUNT(DISTINCT order_id) AS duplicate_rows_removed
FROM raw_orders;

-- Q11: How many raw rows have timestamps stamped in UTC?
-- Expected Answer: 102,224
SELECT COUNT(*) AS utc_raw_rows
FROM raw_orders
WHERE source_system = 'legacy_pos';

-- Q12: Experiment — night orders per assigned user (free_delivery vs control) and % lift
-- Expected Answer: free_delivery = 0.7467, control = 0.6501, lift = +14.85%
WITH user_night AS (
    SELECT customer_id, COUNT(*) AS night_orders
    FROM clean_orders
    WHERE since_launch = TRUE AND is_night = TRUE
    GROUP BY customer_id
),
group_stats AS (
    SELECT
        e.experiment_group,
        AVG(COALESCE(u.night_orders, 0)) AS night_orders_per_user
    FROM experiment_assignment e
    LEFT JOIN user_night u ON e.customer_id = u.customer_id
    GROUP BY e.experiment_group
)
SELECT
    ROUND(MAX(CASE WHEN experiment_group = 'free_delivery' THEN night_orders_per_user END), 4) AS free_delivery_avg,
    ROUND(MAX(CASE WHEN experiment_group = 'control' THEN night_orders_per_user END), 4) AS control_avg,
    ROUND(
        100.0 * (
            MAX(CASE WHEN experiment_group = 'free_delivery' THEN night_orders_per_user END)
            - MAX(CASE WHEN experiment_group = 'control' THEN night_orders_per_user END)
        ) / MAX(CASE WHEN experiment_group = 'control' THEN night_orders_per_user END),
        2
    ) AS pct_lift
FROM group_stats;