-- M4a: Randomisation Check (Group Balance + Pre-Launch Activity)
WITH pre_launch AS (
    SELECT
        customer_id,
        COUNT(*) AS pre_orders,
        SUM(CASE WHEN is_night THEN 1 ELSE 0 END) AS pre_night_orders,
        AVG(gmv) AS pre_avg_gmv
    FROM clean_orders
    WHERE since_launch = FALSE
    GROUP BY customer_id
)
SELECT
    e.experiment_group,
    COUNT(*) AS assigned_users,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 2) AS share_pct,
    ROUND(AVG(COALESCE(p.pre_orders, 0)), 4) AS pre_orders_per_user,
    ROUND(AVG(COALESCE(p.pre_night_orders, 0)), 4) AS pre_night_orders_per_user,
    ROUND(AVG(p.pre_avg_gmv), 2) AS pre_aov
FROM experiment_assignment e
LEFT JOIN pre_launch p ON e.customer_id = p.customer_id
GROUP BY e.experiment_group;

-- M4b: Full Effect (Conversion, Frequency, AOV, Variable Margin, 95% CI & Z-score)
-- Note: Variable CM Q6/Q7 wale formula jaisa hai (fixed store cost & refunds se pehle)
WITH user_night AS (
    SELECT
        o.customer_id,
        COUNT(*) AS night_orders,
        SUM(o.gmv) AS night_gmv,
        SUM(o.delivery_fee) AS night_deliv_fee,
        SUM((0.22 * (o.gmv - o.discount) + o.delivery_fee) - c.rider_cost_per_order - 7.0) AS night_var_cm
    FROM clean_orders o
    JOIN cost_rider_by_hour c ON o.order_hour = c.hour
    WHERE o.since_launch = TRUE AND o.is_night = TRUE
    GROUP BY o.customer_id
),
user_level AS (
    SELECT
        e.experiment_group,
        CASE WHEN COALESCE(u.night_orders, 0) > 0 THEN 1.0 ELSE 0.0 END AS converted,
        COALESCE(u.night_orders, 0)::NUMERIC AS night_orders,
        COALESCE(u.night_var_cm, 0)::NUMERIC AS night_var_cm,
        COALESCE(u.night_gmv, 0)::NUMERIC AS night_gmv,
        COALESCE(u.night_deliv_fee, 0)::NUMERIC AS night_deliv_fee
    FROM experiment_assignment e
    LEFT JOIN user_night u ON e.customer_id = u.customer_id
),
grp AS (
    SELECT
        experiment_group,
        COUNT(*)::NUMERIC AS n,
        SUM(converted) AS buyers,
        SUM(night_orders) AS total_orders,
        SUM(night_gmv) AS total_gmv,
        SUM(night_deliv_fee) AS total_fee,
        AVG(converted) AS conv_m,
        VAR_SAMP(converted) AS conv_v,
        AVG(night_orders) AS ord_m,
        VAR_SAMP(night_orders) AS ord_v,
        AVG(night_var_cm) AS cm_m,
        VAR_SAMP(night_var_cm) AS cm_v
    FROM user_level
    GROUP BY experiment_group
),
pivoted AS (
    SELECT
        MAX(CASE WHEN experiment_group = 'free_delivery' THEN n END) AS n_t,
        MAX(CASE WHEN experiment_group = 'control' THEN n END) AS n_c,
        MAX(CASE WHEN experiment_group = 'free_delivery' THEN conv_m END) AS conv_t,
        MAX(CASE WHEN experiment_group = 'control' THEN conv_m END) AS conv_c,
        MAX(CASE WHEN experiment_group = 'free_delivery' THEN conv_v END) AS conv_vt,
        MAX(CASE WHEN experiment_group = 'control' THEN conv_v END) AS conv_vc,
        MAX(CASE WHEN experiment_group = 'free_delivery' THEN ord_m END) AS ord_t,
        MAX(CASE WHEN experiment_group = 'control' THEN ord_m END) AS ord_c,
        MAX(CASE WHEN experiment_group = 'free_delivery' THEN ord_v END) AS ord_vt,
        MAX(CASE WHEN experiment_group = 'control' THEN ord_v END) AS ord_vc,
        MAX(CASE WHEN experiment_group = 'free_delivery' THEN cm_m END) AS cm_t,
        MAX(CASE WHEN experiment_group = 'control' THEN cm_m END) AS cm_c,
        MAX(CASE WHEN experiment_group = 'free_delivery' THEN cm_v END) AS cm_vt,
        MAX(CASE WHEN experiment_group = 'control' THEN cm_v END) AS cm_vc,
        MAX(CASE WHEN experiment_group = 'free_delivery' THEN total_gmv / NULLIF(total_orders, 0) END) AS aov_t,
        MAX(CASE WHEN experiment_group = 'control' THEN total_gmv / NULLIF(total_orders, 0) END) AS aov_c,
        MAX(CASE WHEN experiment_group = 'free_delivery' THEN total_orders / NULLIF(buyers, 0) END) AS freq_buyer_t,
        MAX(CASE WHEN experiment_group = 'control' THEN total_orders / NULLIF(buyers, 0) END) AS freq_buyer_c,
        MAX(CASE WHEN experiment_group = 'free_delivery' THEN total_fee / NULLIF(total_orders, 0) END) AS fee_t,
        MAX(CASE WHEN experiment_group = 'control' THEN total_fee / NULLIF(total_orders, 0) END) AS fee_c,
        MAX(CASE WHEN experiment_group = 'free_delivery' THEN (cm_m * n) / NULLIF(total_orders, 0) END) AS cm_ord_t,
        MAX(CASE WHEN experiment_group = 'control' THEN (cm_m * n) / NULLIF(total_orders, 0) END) AS cm_ord_c
    FROM grp
)
SELECT
    'Conversion Rate (%)' AS metric,
    ROUND((conv_t * 100)::NUMERIC, 2) AS free_delivery,
    ROUND((conv_c * 100)::NUMERIC, 2) AS control,
    ROUND(((conv_t - conv_c) * 100)::NUMERIC, 2) AS diff,
    ROUND(((conv_t - conv_c - 1.96 * SQRT(conv_vt/n_t + conv_vc/n_c)) * 100)::NUMERIC, 2) AS ci_95_low,
    ROUND(((conv_t - conv_c + 1.96 * SQRT(conv_vt/n_t + conv_vc/n_c)) * 100)::NUMERIC, 2) AS ci_95_high,
    ROUND(((conv_t - conv_c) / NULLIF(SQRT(conv_vt/n_t + conv_vc/n_c), 0))::NUMERIC, 2) AS z_score
FROM pivoted
UNION ALL
SELECT
    'Night Orders / Assigned User',
    ROUND(ord_t::NUMERIC, 4), ROUND(ord_c::NUMERIC, 4), ROUND((ord_t - ord_c)::NUMERIC, 4),
    ROUND((ord_t - ord_c - 1.96 * SQRT(ord_vt/n_t + ord_vc/n_c))::NUMERIC, 4),
    ROUND((ord_t - ord_c + 1.96 * SQRT(ord_vt/n_t + ord_vc/n_c))::NUMERIC, 4),
    ROUND(((ord_t - ord_c) / NULLIF(SQRT(ord_vt/n_t + ord_vc/n_c), 0))::NUMERIC, 2)
FROM pivoted
UNION ALL
SELECT
    'Variable CM / Assigned User (INR)',
    ROUND(cm_t::NUMERIC, 2), ROUND(cm_c::NUMERIC, 2), ROUND((cm_t - cm_c)::NUMERIC, 2),
    ROUND((cm_t - cm_c - 1.96 * SQRT(cm_vt/n_t + cm_vc/n_c))::NUMERIC, 2),
    ROUND((cm_t - cm_c + 1.96 * SQRT(cm_vt/n_t + cm_vc/n_c))::NUMERIC, 2),
    ROUND(((cm_t - cm_c) / NULLIF(SQRT(cm_vt/n_t + cm_vc/n_c), 0))::NUMERIC, 2)
FROM pivoted
UNION ALL
SELECT 'Orders / Buyer (Frequency)', ROUND(freq_buyer_t::NUMERIC, 3), ROUND(freq_buyer_c::NUMERIC, 3), ROUND((freq_buyer_t - freq_buyer_c)::NUMERIC, 3), NULL, NULL, NULL FROM pivoted
UNION ALL
SELECT 'AOV (INR)', ROUND(aov_t::NUMERIC, 2), ROUND(aov_c::NUMERIC, 2), ROUND((aov_t - aov_c)::NUMERIC, 2), NULL, NULL, NULL FROM pivoted
UNION ALL
SELECT 'Avg Delivery Fee (INR)', ROUND(fee_t::NUMERIC, 2), ROUND(fee_c::NUMERIC, 2), ROUND((fee_t - fee_c)::NUMERIC, 2), NULL, NULL, NULL FROM pivoted
UNION ALL
SELECT 'Variable CM / Order (INR)', ROUND(cm_ord_t::NUMERIC, 2), ROUND(cm_ord_c::NUMERIC, 2), ROUND((cm_ord_t - cm_ord_c)::NUMERIC, 2), NULL, NULL, NULL FROM pivoted;

-- M4c: Novelty Effect — Week-by-Week Lift (8 launch weeks)
WITH group_sizes AS (
    SELECT experiment_group, COUNT(*) AS n
    FROM experiment_assignment
    GROUP BY experiment_group
),
weekly AS (
    SELECT
        DATE_TRUNC('week', o.created_at_ist)::DATE AS week_start,
        e.experiment_group,
        COUNT(*) AS night_orders
    FROM clean_orders o
    JOIN experiment_assignment e ON o.customer_id = e.customer_id
    WHERE o.since_launch = TRUE AND o.is_night = TRUE
    GROUP BY 1, 2
),
rates AS (
    SELECT
        w.week_start,
        w.experiment_group,
        w.night_orders::NUMERIC / g.n AS orders_per_user
    FROM weekly w
    JOIN group_sizes g ON w.experiment_group = g.experiment_group
)
SELECT
    week_start,
    ROUND(MAX(CASE WHEN experiment_group = 'free_delivery' THEN orders_per_user END), 4) AS free_deliv_per_user,
    ROUND(MAX(CASE WHEN experiment_group = 'control' THEN orders_per_user END), 4) AS control_per_user,
    ROUND(
        100.0 * (
            MAX(CASE WHEN experiment_group = 'free_delivery' THEN orders_per_user END)
            - MAX(CASE WHEN experiment_group = 'control' THEN orders_per_user END)
        ) / NULLIF(MAX(CASE WHEN experiment_group = 'control' THEN orders_per_user END), 0),
        2
    ) AS pct_lift
FROM rates
GROUP BY week_start
ORDER BY week_start;