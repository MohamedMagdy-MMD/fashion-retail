USE [fashion_retail_intelligence_db];
SELECT * FROM audit.dq_results ORDER BY status DESC, test_name;
SELECT * FROM audit.vw_reconciliation ORDER BY currency_code;
SELECT * FROM analytics.vw_executive_kpis ORDER BY currency_code;
SELECT currency_code, SUM(return_lines) AS return_lines,
 SUM(CONVERT(bigint,potential_excess_refund)) AS flagged_groups
FROM audit.return_reconciliation GROUP BY currency_code;
SELECT currency_code,year_month,net_sales,return_value,return_value_rate_pct
FROM analytics.vw_monthly_performance ORDER BY currency_code,year_month;
