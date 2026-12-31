/*
MMD PROJECT 04 | GLOBAL FASHION RETAIL INTELLIGENCE
SQL Server 2022 | Single master script | SSMS: open and Execute (F5).
Approved change: transaction_key surrogate PK ONLY; all source lines preserved.
No raw table writes, no drops of existing model objects, no FX assumptions.
Run after the six staging tables have been loaded. Allow enough log/disk space.
If a target already exists, stop rather than replace it.
*/
USE [fashion_retail_intelligence_db];
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET LANGUAGE us_english;
SET DATEFIRST 1;

BEGIN TRY
    IF OBJECT_ID(N'staging.raw_transactions',N'U') IS NULL
       OR OBJECT_ID(N'staging.raw_customers',N'U') IS NULL
       OR OBJECT_ID(N'staging.raw_products',N'U') IS NULL
       OR OBJECT_ID(N'staging.raw_stores',N'U') IS NULL
       OR OBJECT_ID(N'staging.raw_employees',N'U') IS NULL
       OR OBJECT_ID(N'staging.raw_discounts',N'U') IS NULL
        THROW 50001, 'Missing staging tables. No changes made.', 1;

    IF EXISTS (
        SELECT 1 FROM sys.objects o JOIN sys.schemas s ON s.schema_id=o.schema_id
        WHERE (s.name='core' AND o.name IN ('dim_customer','dim_product','dim_store','dim_employee','dim_currency','dim_date','fact_sales'))
           OR (s.name='audit' AND o.name IN ('dq_results','duplicate_invoice_keys','exact_duplicate_groups','invoice_issues','return_reconciliation','vw_reconciliation','vw_transaction_quality','vw_quality_summary'))
           OR (s.name='analytics' AND o.name IN ('vw_executive_kpis','vw_monthly_performance','vw_product_performance','vw_store_performance','vw_customer_performance','vw_employee_performance','vw_category_performance','vw_payment_performance','vw_discount_performance'))
    )
        THROW 50002, 'Target objects already exist. Stopped to preserve your existing model; do not drop them blindly.', 1;

    RAISERROR('Phase 1/5: data quality preflight',10,1) WITH NOWAIT;
    BEGIN TRANSACTION;

    IF SCHEMA_ID('core') IS NULL EXEC(N'CREATE SCHEMA core');
    IF SCHEMA_ID('audit') IS NULL EXEC(N'CREATE SCHEMA audit');
    IF SCHEMA_ID('analytics') IS NULL EXEC(N'CREATE SCHEMA analytics');

    CREATE TABLE audit.dq_results (
        test_name nvarchar(150) NOT NULL PRIMARY KEY,
        issue_count bigint NOT NULL,
        severity varchar(10) NOT NULL,
        status varchar(10) NOT NULL,
        notes nvarchar(500) NULL
    );

    DECLARE @source_rows bigint=(SELECT COUNT_BIG(*) FROM staging.raw_transactions);
    INSERT audit.dq_results VALUES
       ('Source record count',ABS(@source_rows-CONVERT(bigint,6416827)),'Critical',
        CASE WHEN @source_rows=6416827 THEN 'PASS' ELSE 'FAIL' END,'Expected source count: 6,416,827');

    INSERT audit.dq_results
    SELECT test_name, issue_count,'Critical',CASE WHEN issue_count=0 THEN 'PASS' ELSE 'FAIL' END,NULL
    FROM (
        SELECT 'Duplicate or Missing Customer IDs' test_name, COUNT_BIG(*)-COUNT_BIG(DISTINCT customer_id) issue_count FROM staging.raw_customers
        UNION ALL SELECT 'Duplicate or Missing Product IDs',COUNT_BIG(*)-COUNT_BIG(DISTINCT product_id) FROM staging.raw_products
        UNION ALL SELECT 'Duplicate or Missing Store IDs',COUNT_BIG(*)-COUNT_BIG(DISTINCT store_id) FROM staging.raw_stores
        UNION ALL SELECT 'Duplicate or Missing Employee IDs',COUNT_BIG(*)-COUNT_BIG(DISTINCT employee_id) FROM staging.raw_employees
        UNION ALL SELECT 'Invalid Production Costs',COUNT_BIG(*) FROM staging.raw_products WHERE production_cost IS NULL OR production_cost<=0
    ) d;

    IF EXISTS (SELECT 1 FROM audit.dq_results WHERE status='FAIL')
    BEGIN
        SELECT * FROM audit.dq_results ORDER BY status,test_name;
        THROW 50003,'Critical source/dimension data quality failure. No model committed.',1;
    END;

    -- One consolidated transaction scan; the join keys have passed uniqueness checks.
    SELECT
        SUM(CONVERT(bigint,CASE WHEN t.invoice_id IS NULL OR TRIM(t.invoice_id)='' OR t.line_number IS NULL OR t.line_number<=0 THEN 1 ELSE 0 END)) missing_keys,
        SUM(CONVERT(bigint,CASE WHEN c.customer_id IS NULL THEN 1 ELSE 0 END)) orphan_customer,
        SUM(CONVERT(bigint,CASE WHEN p.product_id IS NULL THEN 1 ELSE 0 END)) orphan_product,
        SUM(CONVERT(bigint,CASE WHEN s.store_id IS NULL THEN 1 ELSE 0 END)) orphan_store,
        SUM(CONVERT(bigint,CASE WHEN e.employee_id IS NULL THEN 1 ELSE 0 END)) orphan_employee,
        SUM(CONVERT(bigint,CASE WHEN t.transaction_type IS NULL OR t.transaction_type NOT IN ('Sale','Return') THEN 1 ELSE 0 END)) bad_type,
        SUM(CONVERT(bigint,CASE WHEN t.quantity IS NULL OR t.quantity<=0 THEN 1 ELSE 0 END)) bad_quantity,
        SUM(CONVERT(bigint,CASE WHEN t.unit_price IS NULL OR t.unit_price<=0 THEN 1 ELSE 0 END)) bad_price,
        SUM(CONVERT(bigint,CASE WHEN t.line_total IS NULL OR (t.transaction_type='Sale' AND t.line_total<0) OR (t.transaction_type='Return' AND t.line_total>0) THEN 1 ELSE 0 END)) bad_sign,
        SUM(CONVERT(bigint,CASE WHEN t.transaction_date IS NULL THEN 1 ELSE 0 END)) missing_date,
        SUM(CONVERT(bigint,CASE WHEN t.discount IS NULL OR t.discount<0 OR t.discount>1 THEN 1 ELSE 0 END)) bad_discount,
        SUM(CONVERT(bigint,CASE WHEN t.currency IS NULL OR t.currency NOT IN ('USD','EUR','GBP','CNY') THEN 1 ELSE 0 END)) bad_currency,
        SUM(CONVERT(bigint,CASE WHEN e.store_id IS NULL OR e.store_id<>t.store_id THEN 1 ELSE 0 END)) employee_store_mismatch,
        SUM(CONVERT(bigint,CASE WHEN ABS(ABS(t.line_total)-ROUND(t.unit_price*t.quantity*(1-t.discount),2))>0.02 THEN 1 ELSE 0 END)) line_mismatch
    INTO #MMD04_preflight
    FROM staging.raw_transactions t
    LEFT JOIN staging.raw_customers c ON c.customer_id=t.customer_id
    LEFT JOIN staging.raw_products p ON p.product_id=t.product_id
    LEFT JOIN staging.raw_stores s ON s.store_id=t.store_id
    LEFT JOIN staging.raw_employees e ON e.employee_id=t.employee_id;

    INSERT audit.dq_results
    SELECT v.test_name,ISNULL(v.issue_count,0),v.severity,
           CASE WHEN ISNULL(v.issue_count,0)=0 THEN 'PASS' WHEN v.severity='Critical' THEN 'FAIL' ELSE 'REVIEW' END,v.notes
    FROM #MMD04_preflight d CROSS APPLY (VALUES
        ('Missing Invoice Keys',d.missing_keys,'Critical',NULL),
        ('Orphan Customer IDs',d.orphan_customer,'Critical',NULL),
        ('Orphan Product IDs',d.orphan_product,'Critical',NULL),
        ('Orphan Store IDs',d.orphan_store,'Critical',NULL),
        ('Orphan Employee IDs',d.orphan_employee,'Critical',NULL),
        ('Invalid Transaction Types',d.bad_type,'Critical',NULL),
        ('Invalid Quantity',d.bad_quantity,'Critical',NULL),
        ('Invalid Unit Price',d.bad_price,'Critical',NULL),
        ('Invalid Revenue Signs',d.bad_sign,'Critical',NULL),
        ('Missing Transaction Dates',d.missing_date,'Critical',NULL),
        ('Invalid Discounts',d.bad_discount,'Critical',NULL),
        ('Invalid Currency',d.bad_currency,'Critical',NULL),
        ('Employee Store Mismatch',d.employee_store_mismatch,'Review',NULL),
        ('Line Revenue Calculation Mismatch',d.line_mismatch,'Review','Recorded line_total retained; difference threshold 0.02 in native currency.')
    ) v(test_name,issue_count,severity,notes);
    DROP TABLE #MMD04_preflight;

    IF EXISTS (SELECT 1 FROM audit.dq_results WHERE status='FAIL')
    BEGIN
        SELECT * FROM audit.dq_results ORDER BY status,test_name;
        THROW 50004,'Critical data quality failure. No model committed.',1;
    END;

    RAISERROR('Phase 2/5: dimensions and fact (all rows retained)',10,1) WITH NOWAIT;
    CREATE TABLE core.dim_customer (
        customer_id bigint NOT NULL PRIMARY KEY, city nvarchar(255), country nvarchar(150),
        gender nvarchar(30), birth_date date, job_title nvarchar(500)
    );
    INSERT core.dim_customer
    SELECT customer_id,COALESCE(NULLIF(TRIM(city),''),'Unknown'),COALESCE(NULLIF(TRIM(country),''),'Unknown'),
        COALESCE(NULLIF(TRIM(gender),''),'Unknown'),TRY_CONVERT(date,date_of_birth,23),
        COALESCE(NULLIF(TRIM(job_title),''),'Unknown')
    FROM staging.raw_customers;

    CREATE TABLE core.dim_product (
        product_id bigint NOT NULL PRIMARY KEY, category nvarchar(150), sub_category nvarchar(255),
        product_name nvarchar(max), color nvarchar(150), sizes nvarchar(255), production_cost decimal(18,4)
    );
    INSERT core.dim_product
    SELECT product_id,category,sub_category,description_en,COALESCE(NULLIF(TRIM(color),''),'Unknown'),sizes,production_cost
    FROM staging.raw_products;

    CREATE TABLE core.dim_store (
        store_id bigint NOT NULL PRIMARY KEY,country nvarchar(150),city nvarchar(150),store_name nvarchar(255),
        number_of_employees int,zip_code nvarchar(50),latitude decimal(12,8),longitude decimal(12,8)
    );
    INSERT core.dim_store SELECT store_id,country,city,store_name,number_of_employees,zip_code,latitude,longitude FROM staging.raw_stores;

    CREATE TABLE core.dim_employee (
        employee_id bigint NOT NULL PRIMARY KEY,assigned_store_id bigint,position nvarchar(255)
    );
    INSERT core.dim_employee SELECT employee_id,store_id,position FROM staging.raw_employees;

    CREATE TABLE core.dim_currency (
        currency_code varchar(10) NOT NULL PRIMARY KEY,currency_name varchar(100) NOT NULL
    );
    INSERT core.dim_currency VALUES ('USD','US Dollar'),('EUR','Euro'),('GBP','British Pound'),('CNY','Chinese Yuan');

    CREATE TABLE core.dim_date (
        date_key int NOT NULL PRIMARY KEY,full_date date NOT NULL UNIQUE,year_number int,quarter_number int,
        month_number int,month_name varchar(20),year_month char(7),year_month_sort int,
        day_number int,weekday_name varchar(20),is_weekend bit
    );
    DECLARE @first date,@last date;
    SELECT @first=DATEFROMPARTS(YEAR(MIN(transaction_date)),1,1),
           @last=DATEFROMPARTS(YEAR(MAX(transaction_date)),12,31)
    FROM staging.raw_transactions;
    ;WITH dates AS (
        SELECT @first AS d
        UNION ALL SELECT DATEADD(day,1,d) FROM dates WHERE d<@last
    )
    INSERT core.dim_date
    SELECT CONVERT(int,CONVERT(char(8),d,112)),d,YEAR(d),DATEPART(quarter,d),MONTH(d),DATENAME(month,d),
        CONVERT(char(7),d,126),YEAR(d)*100+MONTH(d),DAY(d),DATENAME(weekday,d),
        CONVERT(bit,CASE WHEN DATEPART(weekday,d) IN (6,7) THEN 1 ELSE 0 END)
    FROM dates OPTION(MAXRECURSION 0);

    CREATE TABLE core.fact_sales (
        transaction_key bigint IDENTITY(1,1) NOT NULL,
        invoice_id varchar(100) NOT NULL,line_number int NOT NULL,
        customer_id bigint NOT NULL,product_id bigint NOT NULL,store_id bigint NOT NULL,employee_id bigint NOT NULL,
        date_key int NOT NULL,transaction_date datetime2(0) NOT NULL,currency_code varchar(10) NOT NULL,
        transaction_type varchar(30) NOT NULL,payment_method nvarchar(100),sku nvarchar(255),size nvarchar(100),color nvarchar(150),
        unit_price decimal(18,4) NOT NULL,discount_rate decimal(10,6) NOT NULL,quantity int NOT NULL,
        signed_quantity int NOT NULL,sales_quantity int NOT NULL,return_quantity int NOT NULL,
        pre_discount_sales decimal(28,4) NOT NULL,sales_discount_value decimal(28,4) NOT NULL,
        gross_sales decimal(28,4) NOT NULL,return_value decimal(28,4) NOT NULL,net_sales decimal(28,4) NOT NULL,
        source_invoice_total decimal(18,4),is_return bit NOT NULL
    );
    INSERT core.fact_sales WITH (TABLOCK) (
        invoice_id,line_number,customer_id,product_id,store_id,employee_id,date_key,transaction_date,currency_code,
        transaction_type,payment_method,sku,size,color,unit_price,discount_rate,quantity,signed_quantity,sales_quantity,
        return_quantity,pre_discount_sales,sales_discount_value,gross_sales,return_value,net_sales,source_invoice_total,is_return
    )
    SELECT invoice_id,line_number,customer_id,product_id,store_id,employee_id,
        CONVERT(int,CONVERT(char(8),transaction_date,112)),transaction_date,currency,
        transaction_type,COALESCE(NULLIF(TRIM(payment_method),''),'Unknown'),sku,
        COALESCE(NULLIF(TRIM(size),''),'Unknown'),COALESCE(NULLIF(TRIM(color),''),'Unknown'),
        unit_price,discount,quantity,
        CASE WHEN transaction_type='Return' THEN -quantity ELSE quantity END,
        CASE WHEN transaction_type='Sale' THEN quantity ELSE 0 END,
        CASE WHEN transaction_type='Return' THEN quantity ELSE 0 END,
        CASE WHEN transaction_type='Sale' THEN unit_price*quantity ELSE 0 END,
        CASE WHEN transaction_type='Sale' THEN unit_price*quantity-line_total ELSE 0 END,
        CASE WHEN transaction_type='Sale' THEN line_total ELSE 0 END,
        CASE WHEN transaction_type='Return' THEN ABS(line_total) ELSE 0 END,
        line_total,invoice_total,CONVERT(bit,CASE WHEN transaction_type='Return' THEN 1 ELSE 0 END)
    FROM staging.raw_transactions;

    CREATE CLUSTERED COLUMNSTORE INDEX CCI_fact_sales ON core.fact_sales;
    ALTER TABLE core.fact_sales ADD CONSTRAINT PK_fact_sales PRIMARY KEY NONCLUSTERED(transaction_key);
    ALTER TABLE core.fact_sales WITH CHECK ADD
        CONSTRAINT FK_fact_customer FOREIGN KEY(customer_id) REFERENCES core.dim_customer(customer_id),
        CONSTRAINT FK_fact_product FOREIGN KEY(product_id) REFERENCES core.dim_product(product_id),
        CONSTRAINT FK_fact_store FOREIGN KEY(store_id) REFERENCES core.dim_store(store_id),
        CONSTRAINT FK_fact_employee FOREIGN KEY(employee_id) REFERENCES core.dim_employee(employee_id),
        CONSTRAINT FK_fact_date FOREIGN KEY(date_key) REFERENCES core.dim_date(date_key),
        CONSTRAINT FK_fact_currency FOREIGN KEY(currency_code) REFERENCES core.dim_currency(currency_code);

    RAISERROR('Phase 3/5: audit duplicate keys, invoices and return exposure',10,1) WITH NOWAIT;
    SELECT invoice_id,line_number,COUNT_BIG(*) AS source_rows,COUNT_BIG(*)-1 AS excess_rows
    INTO audit.duplicate_invoice_keys
    FROM staging.raw_transactions GROUP BY invoice_id,line_number HAVING COUNT_BIG(*)>1;
    CREATE UNIQUE CLUSTERED INDEX IX_duplicate_invoice_keys ON audit.duplicate_invoice_keys(invoice_id,line_number);

    INSERT audit.dq_results
    SELECT 'Duplicate Invoice Lines',COALESCE(SUM(excess_rows),0),'Review',
        CASE WHEN COALESCE(SUM(excess_rows),0)=0 THEN 'PASS' ELSE 'REVIEW' END,
        'Original invoice_id + line_number repeats. Technical key preserves every original line.'
    FROM audit.duplicate_invoice_keys;

    SELECT t.invoice_id,t.line_number,t.customer_id,t.product_id,t.size,t.color,t.unit_price,t.quantity,t.transaction_date,
        t.discount,t.line_total,t.store_id,t.employee_id,t.currency,t.currency_symbol,t.sku,t.transaction_type,t.payment_method,t.invoice_total,
        COUNT_BIG(*) AS source_rows,COUNT_BIG(*)-1 AS excess_rows
    INTO audit.exact_duplicate_groups
    FROM staging.raw_transactions t
    JOIN audit.duplicate_invoice_keys k ON k.invoice_id=t.invoice_id AND k.line_number=t.line_number
    GROUP BY t.invoice_id,t.line_number,t.customer_id,t.product_id,t.size,t.color,t.unit_price,t.quantity,t.transaction_date,
        t.discount,t.line_total,t.store_id,t.employee_id,t.currency,t.currency_symbol,t.sku,t.transaction_type,t.payment_method,t.invoice_total
    HAVING COUNT_BIG(*)>1;

    INSERT audit.dq_results
    SELECT 'Exact Duplicate Excess Rows',COALESCE(SUM(excess_rows),0),'Review',
        CASE WHEN COALESCE(SUM(excess_rows),0)=0 THEN 'PASS' ELSE 'REVIEW' END,
        'All 19 source fields compared using SQL equality; no row deleted.'
    FROM audit.exact_duplicate_groups;

    INSERT audit.dq_results
    SELECT 'Alternative Key Excess Rows',COALESCE(SUM(n-1),0),'Review',
        CASE WHEN COALESCE(SUM(n-1),0)=0 THEN 'PASS' ELSE 'REVIEW' END,
        'invoice_id + line_number + transaction_type + transaction_date + product_id is not assumed unique.'
    FROM (
        SELECT COUNT_BIG(*) n FROM staging.raw_transactions t
        JOIN audit.duplicate_invoice_keys k ON k.invoice_id=t.invoice_id AND k.line_number=t.line_number
        GROUP BY t.invoice_id,t.line_number,t.transaction_type,t.transaction_date,t.product_id HAVING COUNT_BIG(*)>1
    ) q;

    -- Invoice groups are provisional; repeated references are not unique business events.
    SELECT invoice_id,transaction_type,transaction_date,store_id,currency AS currency_code,
        COUNT_BIG(*) AS line_count,
        COUNT_BIG(*)-COUNT_BIG(invoice_total) AS missing_invoice_totals,
        MIN(invoice_total) AS min_invoice_total,MAX(invoice_total) AS max_invoice_total,
        SUM(CONVERT(decimal(28,4),line_total)) AS recorded_line_total
    INTO #MMD04_invoice
    FROM staging.raw_transactions
    GROUP BY invoice_id,transaction_type,transaction_date,store_id,currency;

    SELECT *,
       CONVERT(bit,CASE WHEN min_invoice_total<>max_invoice_total THEN 1 ELSE 0 END) AS inconsistent_invoice_total,
       CONVERT(bit,CASE WHEN missing_invoice_totals=0 AND min_invoice_total=max_invoice_total
          AND ABS(ABS(CONVERT(decimal(37,4),recorded_line_total))-ABS(CONVERT(decimal(37,4),min_invoice_total)))>0.02 THEN 1 ELSE 0 END) AS invoice_amount_mismatch
    INTO audit.invoice_issues
    FROM #MMD04_invoice
    WHERE missing_invoice_totals>0 OR min_invoice_total<>max_invoice_total
       OR (missing_invoice_totals=0 AND min_invoice_total=max_invoice_total
           AND ABS(ABS(CONVERT(decimal(37,4),recorded_line_total))-ABS(CONVERT(decimal(37,4),min_invoice_total)))>0.02);
    DROP TABLE #MMD04_invoice;
    CREATE UNIQUE CLUSTERED INDEX IX_invoice_issues ON audit.invoice_issues(invoice_id,transaction_type,transaction_date,store_id,currency_code);

    INSERT audit.dq_results
    SELECT v.test_name,v.issue_count,'Review',CASE WHEN v.issue_count=0 THEN 'PASS' ELSE 'REVIEW' END,
       'Invoice groups use reference, type, timestamp, store and currency; invoice_total is never added across lines.'
    FROM (SELECT
       COUNT_BIG(CASE WHEN missing_invoice_totals>0 THEN 1 END) missing_groups,
       COUNT_BIG(CASE WHEN inconsistent_invoice_total=1 THEN 1 END) inconsistent_groups,
       COUNT_BIG(CASE WHEN invoice_amount_mismatch=1 THEN 1 END) mismatch_groups
       FROM audit.invoice_issues) x
    CROSS APPLY(VALUES ('Missing Invoice Totals (Groups)',x.missing_groups),
       ('Inconsistent Invoice Totals (Groups)',x.inconsistent_groups),
       ('Invoice Amount Mismatches (Groups)',x.mismatch_groups)) v(test_name,issue_count);

    -- Candidate RET -> INV link is an audit heuristic, not a verified return event ID.
    SELECT invoice_id AS return_invoice_id,
        CONVERT(varchar(100),CASE WHEN LEFT(invoice_id,4)='RET-' THEN STUFF(invoice_id,1,4,'INV-') END) AS candidate_sale_invoice_id,
        customer_id,product_id,store_id,currency AS currency_code,COUNT_BIG(*) AS return_lines,
        SUM(CONVERT(bigint,quantity)) AS returned_quantity,SUM(CONVERT(decimal(28,4),ABS(line_total))) AS refunded_value
    INTO #MMD04_returns
    FROM staging.raw_transactions WHERE transaction_type='Return'
    GROUP BY invoice_id,customer_id,product_id,store_id,currency;
    CREATE UNIQUE CLUSTERED INDEX IX_MMD04_returns ON #MMD04_returns(return_invoice_id,customer_id,product_id,store_id,currency_code);
    CREATE NONCLUSTERED INDEX IX_MMD04_candidate ON #MMD04_returns(candidate_sale_invoice_id,customer_id,product_id,store_id,currency_code);

    SELECT t.invoice_id,t.customer_id,t.product_id,t.store_id,t.currency AS currency_code,
        SUM(CONVERT(bigint,t.quantity)) AS sold_quantity,SUM(CONVERT(decimal(28,4),t.line_total)) AS sold_value
    INTO #MMD04_sales_match
    FROM staging.raw_transactions t
    WHERE t.transaction_type='Sale' AND EXISTS(
        SELECT 1 FROM #MMD04_returns r WHERE r.candidate_sale_invoice_id=t.invoice_id AND r.customer_id=t.customer_id
            AND r.product_id=t.product_id AND r.store_id=t.store_id AND r.currency_code=t.currency
    )
    GROUP BY t.invoice_id,t.customer_id,t.product_id,t.store_id,t.currency;
    CREATE UNIQUE CLUSTERED INDEX IX_MMD04_sales_match ON #MMD04_sales_match(invoice_id,customer_id,product_id,store_id,currency_code);

    SELECT r.*,s.sold_quantity,s.sold_value,
        CONVERT(bit,CASE WHEN s.invoice_id IS NULL THEN 1 ELSE 0 END) AS unmatched_return,
        CONVERT(bit,CASE WHEN s.invoice_id IS NOT NULL AND r.returned_quantity>s.sold_quantity THEN 1 ELSE 0 END) AS potential_excess_quantity,
        CONVERT(bit,CASE WHEN s.invoice_id IS NOT NULL AND r.refunded_value>s.sold_value+0.02 THEN 1 ELSE 0 END) AS potential_excess_refund
    INTO audit.return_reconciliation
    FROM #MMD04_returns r LEFT JOIN #MMD04_sales_match s ON s.invoice_id=r.candidate_sale_invoice_id AND s.customer_id=r.customer_id
        AND s.product_id=r.product_id AND s.store_id=r.store_id AND s.currency_code=r.currency_code;
    DROP TABLE #MMD04_returns;
    DROP TABLE #MMD04_sales_match;
    CREATE UNIQUE CLUSTERED INDEX IX_return_reconciliation ON audit.return_reconciliation(return_invoice_id,customer_id,product_id,store_id,currency_code);

    INSERT audit.dq_results
    SELECT v.test_name,v.issue_count,'Review',CASE WHEN v.issue_count=0 THEN 'PASS' ELSE 'REVIEW' END,
        'Candidate original-sale match only; potential anomalies, not confirmed incorrect refunds.'
    FROM (SELECT COALESCE(SUM(CASE WHEN unmatched_return=1 THEN return_lines ELSE CONVERT(bigint,0) END),0) unmatched_lines,
        COUNT_BIG(CASE WHEN potential_excess_quantity=1 THEN 1 END) excess_quantity_groups,
        COUNT_BIG(CASE WHEN potential_excess_refund=1 THEN 1 END) excess_refund_groups
        FROM audit.return_reconciliation) x
    CROSS APPLY(VALUES ('Unmatched Return Lines',x.unmatched_lines),
        ('Potential Excess Quantity Groups',x.excess_quantity_groups),
        ('Potential Excess Refund Groups',x.excess_refund_groups)) v(test_name,issue_count);

    RAISERROR('Phase 4/5: analytics views and reconciliation',10,1) WITH NOWAIT;
    EXEC(N'CREATE VIEW audit.vw_quality_summary AS
SELECT test_name,issue_count,severity,status,notes FROM audit.dq_results');

    EXEC(N'CREATE VIEW audit.vw_transaction_quality AS
SELECT f.transaction_key,f.invoice_id,f.line_number,f.transaction_type,f.transaction_date,f.customer_id,f.product_id,f.store_id,
       f.currency_code,f.net_sales,
       CONVERT(bit,CASE WHEN k.invoice_id IS NOT NULL THEN 1 ELSE 0 END) AS duplicate_invoice_key,
       CONVERT(bit,CASE WHEN ABS(ABS(f.net_sales)-ROUND(f.unit_price*f.quantity*(1-f.discount_rate),2))>0.02 THEN 1 ELSE 0 END) AS line_revenue_mismatch,
       ISNULL(i.inconsistent_invoice_total,0) AS inconsistent_invoice_total,
       ISNULL(i.invoice_amount_mismatch,0) AS invoice_amount_mismatch,
       CONVERT(bit,CASE WHEN i.missing_invoice_totals>0 THEN 1 ELSE 0 END) AS missing_invoice_total,
       ISNULL(r.unmatched_return,0) AS unmatched_return,
       ISNULL(r.potential_excess_quantity,0) AS potential_excess_quantity,
       ISNULL(r.potential_excess_refund,0) AS potential_excess_refund
FROM core.fact_sales f
LEFT JOIN audit.duplicate_invoice_keys k ON k.invoice_id=f.invoice_id AND k.line_number=f.line_number
LEFT JOIN audit.invoice_issues i ON i.invoice_id=f.invoice_id AND i.transaction_type=f.transaction_type AND i.transaction_date=f.transaction_date
    AND i.store_id=f.store_id AND i.currency_code=f.currency_code
LEFT JOIN audit.return_reconciliation r ON f.is_return=1 AND r.return_invoice_id=f.invoice_id AND r.customer_id=f.customer_id
    AND r.product_id=f.product_id AND r.store_id=f.store_id AND r.currency_code=f.currency_code
WHERE k.invoice_id IS NOT NULL OR i.invoice_id IS NOT NULL OR r.unmatched_return=1 OR r.potential_excess_quantity=1
    OR r.potential_excess_refund=1 OR ABS(ABS(f.net_sales)-ROUND(f.unit_price*f.quantity*(1-f.discount_rate),2))>0.02');

    EXEC(N'CREATE VIEW audit.vw_reconciliation AS
WITH raw AS (
    SELECT currency AS currency_code,COUNT_BIG(*) AS source_rows,SUM(CONVERT(decimal(28,4),line_total)) AS source_net_sales,
        SUM(CONVERT(decimal(28,4),CASE WHEN transaction_type=''Sale'' THEN line_total ELSE 0 END)) AS source_gross_sales,
        SUM(CONVERT(decimal(28,4),CASE WHEN transaction_type=''Return'' THEN ABS(line_total) ELSE 0 END)) AS source_return_value,
        SUM(CONVERT(bigint,CASE WHEN transaction_type=''Sale'' THEN quantity ELSE 0 END)) AS source_sales_quantity,
        SUM(CONVERT(bigint,CASE WHEN transaction_type=''Return'' THEN quantity ELSE 0 END)) AS source_return_quantity,
        COUNT_BIG(CASE WHEN transaction_type=''Sale'' THEN 1 END) AS source_sale_lines,
        COUNT_BIG(CASE WHEN transaction_type=''Return'' THEN 1 END) AS source_return_lines
    FROM staging.raw_transactions GROUP BY currency
), model AS (
    SELECT currency_code,COUNT_BIG(*) AS model_rows,SUM(net_sales) AS model_net_sales,SUM(gross_sales) AS model_gross_sales,
        SUM(return_value) AS model_return_value,SUM(CONVERT(bigint,sales_quantity)) AS model_sales_quantity,
        SUM(CONVERT(bigint,return_quantity)) AS model_return_quantity,
        COUNT_BIG(CASE WHEN is_return=0 THEN 1 END) AS model_sale_lines,COUNT_BIG(CASE WHEN is_return=1 THEN 1 END) AS model_return_lines
    FROM core.fact_sales GROUP BY currency_code
)
SELECT COALESCE(r.currency_code,m.currency_code) AS currency_code,r.source_rows,m.model_rows,
    m.model_rows-r.source_rows AS row_difference,r.source_net_sales,m.model_net_sales,
    CONVERT(decimal(37,4),m.model_net_sales)-CONVERT(decimal(37,4),r.source_net_sales) AS revenue_difference,
    r.source_gross_sales,m.model_gross_sales,r.source_return_value,m.model_return_value,
    r.source_sales_quantity,m.model_sales_quantity,r.source_return_quantity,m.model_return_quantity,
    r.source_sale_lines,m.model_sale_lines,r.source_return_lines,m.model_return_lines,
    CASE WHEN r.source_rows=m.model_rows AND r.source_net_sales=m.model_net_sales AND r.source_gross_sales=m.model_gross_sales
        AND r.source_return_value=m.model_return_value AND r.source_sales_quantity=m.model_sales_quantity
        AND r.source_return_quantity=m.model_return_quantity AND r.source_sale_lines=m.model_sale_lines
        AND r.source_return_lines=m.model_return_lines THEN ''PASS'' ELSE ''FAIL'' END AS validation_status
FROM raw r FULL OUTER JOIN model m ON r.currency_code=m.currency_code');

    EXEC(N'CREATE VIEW analytics.vw_executive_kpis AS
SELECT f.currency_code,
       COUNT_BIG(*) AS total_transactions,
       COUNT_BIG(CASE WHEN f.is_return=0 THEN 1 END) AS sale_lines,
       COUNT_BIG(CASE WHEN f.is_return=1 THEN 1 END) AS return_lines,
       COUNT(DISTINCT CASE WHEN f.is_return=0 THEN f.invoice_id END) AS sales_invoices,
       COUNT(DISTINCT CASE WHEN f.is_return=1 THEN f.invoice_id END) AS return_invoice_references,
       COUNT(DISTINCT f.customer_id) AS total_customers,
       SUM(CONVERT(bigint,f.sales_quantity)) AS sales_quantity,
       SUM(CONVERT(bigint,f.return_quantity)) AS return_quantity,
       SUM(CONVERT(bigint,f.signed_quantity)) AS net_quantity,
       SUM(f.pre_discount_sales) AS pre_discount_sales,
       SUM(f.sales_discount_value) AS sales_discount_value,
       SUM(f.gross_sales) AS gross_sales,SUM(f.return_value) AS return_value,SUM(f.net_sales) AS net_sales,
       CONVERT(decimal(18,6),100.0*SUM(CONVERT(bigint,f.return_quantity))/NULLIF(SUM(CONVERT(bigint,f.sales_quantity)),0)) AS return_quantity_rate_pct,
       CONVERT(decimal(18,6),100.0*CONVERT(decimal(28,4),SUM(f.return_value))/NULLIF(CONVERT(decimal(28,4),SUM(f.gross_sales)),0)) AS return_value_rate_pct
FROM core.fact_sales f 
GROUP BY f.currency_code');

    EXEC(N'CREATE VIEW analytics.vw_monthly_performance AS
SELECT f.currency_code,d.year_number,d.month_number,d.year_month,d.year_month_sort,
       COUNT_BIG(*) AS total_transactions,
       COUNT_BIG(CASE WHEN f.is_return=0 THEN 1 END) AS sale_lines,
       COUNT_BIG(CASE WHEN f.is_return=1 THEN 1 END) AS return_lines,
       COUNT(DISTINCT CASE WHEN f.is_return=0 THEN f.invoice_id END) AS sales_invoices,
       COUNT(DISTINCT CASE WHEN f.is_return=1 THEN f.invoice_id END) AS return_invoice_references,
       COUNT(DISTINCT f.customer_id) AS total_customers,
       SUM(CONVERT(bigint,f.sales_quantity)) AS sales_quantity,
       SUM(CONVERT(bigint,f.return_quantity)) AS return_quantity,
       SUM(CONVERT(bigint,f.signed_quantity)) AS net_quantity,
       SUM(f.pre_discount_sales) AS pre_discount_sales,
       SUM(f.sales_discount_value) AS sales_discount_value,
       SUM(f.gross_sales) AS gross_sales,SUM(f.return_value) AS return_value,SUM(f.net_sales) AS net_sales,
       CONVERT(decimal(18,6),100.0*SUM(CONVERT(bigint,f.return_quantity))/NULLIF(SUM(CONVERT(bigint,f.sales_quantity)),0)) AS return_quantity_rate_pct,
       CONVERT(decimal(18,6),100.0*CONVERT(decimal(28,4),SUM(f.return_value))/NULLIF(CONVERT(decimal(28,4),SUM(f.gross_sales)),0)) AS return_value_rate_pct
FROM core.fact_sales f JOIN core.dim_date d ON d.date_key=f.date_key
GROUP BY f.currency_code,d.year_number,d.month_number,d.year_month,d.year_month_sort');

    EXEC(N'CREATE VIEW analytics.vw_product_performance AS
SELECT f.currency_code,f.product_id,p.category,p.sub_category,
       COUNT_BIG(*) AS total_transactions,
       COUNT_BIG(CASE WHEN f.is_return=0 THEN 1 END) AS sale_lines,
       COUNT_BIG(CASE WHEN f.is_return=1 THEN 1 END) AS return_lines,
       COUNT(DISTINCT CASE WHEN f.is_return=0 THEN f.invoice_id END) AS sales_invoices,
       COUNT(DISTINCT CASE WHEN f.is_return=1 THEN f.invoice_id END) AS return_invoice_references,
       COUNT(DISTINCT f.customer_id) AS total_customers,
       SUM(CONVERT(bigint,f.sales_quantity)) AS sales_quantity,
       SUM(CONVERT(bigint,f.return_quantity)) AS return_quantity,
       SUM(CONVERT(bigint,f.signed_quantity)) AS net_quantity,
       SUM(f.pre_discount_sales) AS pre_discount_sales,
       SUM(f.sales_discount_value) AS sales_discount_value,
       SUM(f.gross_sales) AS gross_sales,SUM(f.return_value) AS return_value,SUM(f.net_sales) AS net_sales,
       CONVERT(decimal(18,6),100.0*SUM(CONVERT(bigint,f.return_quantity))/NULLIF(SUM(CONVERT(bigint,f.sales_quantity)),0)) AS return_quantity_rate_pct,
       CONVERT(decimal(18,6),100.0*CONVERT(decimal(28,4),SUM(f.return_value))/NULLIF(CONVERT(decimal(28,4),SUM(f.gross_sales)),0)) AS return_value_rate_pct
FROM core.fact_sales f JOIN core.dim_product p ON p.product_id=f.product_id
GROUP BY f.currency_code,f.product_id,p.category,p.sub_category');

    EXEC(N'CREATE VIEW analytics.vw_store_performance AS
SELECT f.currency_code,f.store_id,s.store_name,s.country,s.city,
       COUNT_BIG(*) AS total_transactions,
       COUNT_BIG(CASE WHEN f.is_return=0 THEN 1 END) AS sale_lines,
       COUNT_BIG(CASE WHEN f.is_return=1 THEN 1 END) AS return_lines,
       COUNT(DISTINCT CASE WHEN f.is_return=0 THEN f.invoice_id END) AS sales_invoices,
       COUNT(DISTINCT CASE WHEN f.is_return=1 THEN f.invoice_id END) AS return_invoice_references,
       COUNT(DISTINCT f.customer_id) AS total_customers,
       SUM(CONVERT(bigint,f.sales_quantity)) AS sales_quantity,
       SUM(CONVERT(bigint,f.return_quantity)) AS return_quantity,
       SUM(CONVERT(bigint,f.signed_quantity)) AS net_quantity,
       SUM(f.pre_discount_sales) AS pre_discount_sales,
       SUM(f.sales_discount_value) AS sales_discount_value,
       SUM(f.gross_sales) AS gross_sales,SUM(f.return_value) AS return_value,SUM(f.net_sales) AS net_sales,
       CONVERT(decimal(18,6),100.0*SUM(CONVERT(bigint,f.return_quantity))/NULLIF(SUM(CONVERT(bigint,f.sales_quantity)),0)) AS return_quantity_rate_pct,
       CONVERT(decimal(18,6),100.0*CONVERT(decimal(28,4),SUM(f.return_value))/NULLIF(CONVERT(decimal(28,4),SUM(f.gross_sales)),0)) AS return_value_rate_pct
FROM core.fact_sales f JOIN core.dim_store s ON s.store_id=f.store_id
GROUP BY f.currency_code,f.store_id,s.store_name,s.country,s.city');

    EXEC(N'CREATE VIEW analytics.vw_customer_performance AS
SELECT f.currency_code,f.customer_id,
       COUNT_BIG(*) AS total_transactions,
       COUNT_BIG(CASE WHEN f.is_return=0 THEN 1 END) AS sale_lines,
       COUNT_BIG(CASE WHEN f.is_return=1 THEN 1 END) AS return_lines,
       COUNT(DISTINCT CASE WHEN f.is_return=0 THEN f.invoice_id END) AS sales_invoices,
       COUNT(DISTINCT CASE WHEN f.is_return=1 THEN f.invoice_id END) AS return_invoice_references,
       COUNT(DISTINCT f.customer_id) AS total_customers,
       SUM(CONVERT(bigint,f.sales_quantity)) AS sales_quantity,
       SUM(CONVERT(bigint,f.return_quantity)) AS return_quantity,
       SUM(CONVERT(bigint,f.signed_quantity)) AS net_quantity,
       SUM(f.pre_discount_sales) AS pre_discount_sales,
       SUM(f.sales_discount_value) AS sales_discount_value,
       SUM(f.gross_sales) AS gross_sales,SUM(f.return_value) AS return_value,SUM(f.net_sales) AS net_sales,
       CONVERT(decimal(18,6),100.0*SUM(CONVERT(bigint,f.return_quantity))/NULLIF(SUM(CONVERT(bigint,f.sales_quantity)),0)) AS return_quantity_rate_pct,
       CONVERT(decimal(18,6),100.0*CONVERT(decimal(28,4),SUM(f.return_value))/NULLIF(CONVERT(decimal(28,4),SUM(f.gross_sales)),0)) AS return_value_rate_pct
FROM core.fact_sales f 
GROUP BY f.currency_code,f.customer_id');

    EXEC(N'CREATE VIEW analytics.vw_employee_performance AS
SELECT f.currency_code,f.employee_id,f.store_id,
       COUNT_BIG(*) AS total_transactions,
       COUNT_BIG(CASE WHEN f.is_return=0 THEN 1 END) AS sale_lines,
       COUNT_BIG(CASE WHEN f.is_return=1 THEN 1 END) AS return_lines,
       COUNT(DISTINCT CASE WHEN f.is_return=0 THEN f.invoice_id END) AS sales_invoices,
       COUNT(DISTINCT CASE WHEN f.is_return=1 THEN f.invoice_id END) AS return_invoice_references,
       COUNT(DISTINCT f.customer_id) AS total_customers,
       SUM(CONVERT(bigint,f.sales_quantity)) AS sales_quantity,
       SUM(CONVERT(bigint,f.return_quantity)) AS return_quantity,
       SUM(CONVERT(bigint,f.signed_quantity)) AS net_quantity,
       SUM(f.pre_discount_sales) AS pre_discount_sales,
       SUM(f.sales_discount_value) AS sales_discount_value,
       SUM(f.gross_sales) AS gross_sales,SUM(f.return_value) AS return_value,SUM(f.net_sales) AS net_sales,
       CONVERT(decimal(18,6),100.0*SUM(CONVERT(bigint,f.return_quantity))/NULLIF(SUM(CONVERT(bigint,f.sales_quantity)),0)) AS return_quantity_rate_pct,
       CONVERT(decimal(18,6),100.0*CONVERT(decimal(28,4),SUM(f.return_value))/NULLIF(CONVERT(decimal(28,4),SUM(f.gross_sales)),0)) AS return_value_rate_pct
FROM core.fact_sales f 
GROUP BY f.currency_code,f.employee_id,f.store_id');

    EXEC(N'CREATE VIEW analytics.vw_category_performance AS
SELECT f.currency_code,p.category,p.sub_category,
       COUNT_BIG(*) AS total_transactions,
       COUNT_BIG(CASE WHEN f.is_return=0 THEN 1 END) AS sale_lines,
       COUNT_BIG(CASE WHEN f.is_return=1 THEN 1 END) AS return_lines,
       COUNT(DISTINCT CASE WHEN f.is_return=0 THEN f.invoice_id END) AS sales_invoices,
       COUNT(DISTINCT CASE WHEN f.is_return=1 THEN f.invoice_id END) AS return_invoice_references,
       COUNT(DISTINCT f.customer_id) AS total_customers,
       SUM(CONVERT(bigint,f.sales_quantity)) AS sales_quantity,
       SUM(CONVERT(bigint,f.return_quantity)) AS return_quantity,
       SUM(CONVERT(bigint,f.signed_quantity)) AS net_quantity,
       SUM(f.pre_discount_sales) AS pre_discount_sales,
       SUM(f.sales_discount_value) AS sales_discount_value,
       SUM(f.gross_sales) AS gross_sales,SUM(f.return_value) AS return_value,SUM(f.net_sales) AS net_sales,
       CONVERT(decimal(18,6),100.0*SUM(CONVERT(bigint,f.return_quantity))/NULLIF(SUM(CONVERT(bigint,f.sales_quantity)),0)) AS return_quantity_rate_pct,
       CONVERT(decimal(18,6),100.0*CONVERT(decimal(28,4),SUM(f.return_value))/NULLIF(CONVERT(decimal(28,4),SUM(f.gross_sales)),0)) AS return_value_rate_pct
FROM core.fact_sales f JOIN core.dim_product p ON p.product_id=f.product_id
GROUP BY f.currency_code,p.category,p.sub_category');

    EXEC(N'CREATE VIEW analytics.vw_payment_performance AS
SELECT f.currency_code,f.payment_method,
       COUNT_BIG(*) AS total_transactions,
       COUNT_BIG(CASE WHEN f.is_return=0 THEN 1 END) AS sale_lines,
       COUNT_BIG(CASE WHEN f.is_return=1 THEN 1 END) AS return_lines,
       COUNT(DISTINCT CASE WHEN f.is_return=0 THEN f.invoice_id END) AS sales_invoices,
       COUNT(DISTINCT CASE WHEN f.is_return=1 THEN f.invoice_id END) AS return_invoice_references,
       COUNT(DISTINCT f.customer_id) AS total_customers,
       SUM(CONVERT(bigint,f.sales_quantity)) AS sales_quantity,
       SUM(CONVERT(bigint,f.return_quantity)) AS return_quantity,
       SUM(CONVERT(bigint,f.signed_quantity)) AS net_quantity,
       SUM(f.pre_discount_sales) AS pre_discount_sales,
       SUM(f.sales_discount_value) AS sales_discount_value,
       SUM(f.gross_sales) AS gross_sales,SUM(f.return_value) AS return_value,SUM(f.net_sales) AS net_sales,
       CONVERT(decimal(18,6),100.0*SUM(CONVERT(bigint,f.return_quantity))/NULLIF(SUM(CONVERT(bigint,f.sales_quantity)),0)) AS return_quantity_rate_pct,
       CONVERT(decimal(18,6),100.0*CONVERT(decimal(28,4),SUM(f.return_value))/NULLIF(CONVERT(decimal(28,4),SUM(f.gross_sales)),0)) AS return_value_rate_pct
FROM core.fact_sales f 
GROUP BY f.currency_code,f.payment_method');

    EXEC(N'CREATE VIEW analytics.vw_discount_performance AS
SELECT f.currency_code,f.discount_rate,
       COUNT_BIG(*) AS total_transactions,
       COUNT_BIG(CASE WHEN f.is_return=0 THEN 1 END) AS sale_lines,
       COUNT_BIG(CASE WHEN f.is_return=1 THEN 1 END) AS return_lines,
       COUNT(DISTINCT CASE WHEN f.is_return=0 THEN f.invoice_id END) AS sales_invoices,
       COUNT(DISTINCT CASE WHEN f.is_return=1 THEN f.invoice_id END) AS return_invoice_references,
       COUNT(DISTINCT f.customer_id) AS total_customers,
       SUM(CONVERT(bigint,f.sales_quantity)) AS sales_quantity,
       SUM(CONVERT(bigint,f.return_quantity)) AS return_quantity,
       SUM(CONVERT(bigint,f.signed_quantity)) AS net_quantity,
       SUM(f.pre_discount_sales) AS pre_discount_sales,
       SUM(f.sales_discount_value) AS sales_discount_value,
       SUM(f.gross_sales) AS gross_sales,SUM(f.return_value) AS return_value,SUM(f.net_sales) AS net_sales,
       CONVERT(decimal(18,6),100.0*SUM(CONVERT(bigint,f.return_quantity))/NULLIF(SUM(CONVERT(bigint,f.sales_quantity)),0)) AS return_quantity_rate_pct,
       CONVERT(decimal(18,6),100.0*CONVERT(decimal(28,4),SUM(f.return_value))/NULLIF(CONVERT(decimal(28,4),SUM(f.gross_sales)),0)) AS return_value_rate_pct
FROM core.fact_sales f 
GROUP BY f.currency_code,f.discount_rate');


    RAISERROR('Phase 5/5: final structural and financial validations',10,1) WITH NOWAIT;
    INSERT audit.dq_results
    SELECT v.test_name,ABS(v.source_count-v.model_count),'Critical',
        CASE WHEN v.source_count=v.model_count THEN 'PASS' ELSE 'FAIL' END,'Source/model row-count parity.'
    FROM (VALUES
        ('Fact row reconciliation',@source_rows,(SELECT COUNT_BIG(*) FROM core.fact_sales)),
        ('Customer dimension reconciliation',(SELECT COUNT_BIG(*) FROM staging.raw_customers),(SELECT COUNT_BIG(*) FROM core.dim_customer)),
        ('Product dimension reconciliation',(SELECT COUNT_BIG(*) FROM staging.raw_products),(SELECT COUNT_BIG(*) FROM core.dim_product)),
        ('Store dimension reconciliation',(SELECT COUNT_BIG(*) FROM staging.raw_stores),(SELECT COUNT_BIG(*) FROM core.dim_store)),
        ('Employee dimension reconciliation',(SELECT COUNT_BIG(*) FROM staging.raw_employees),(SELECT COUNT_BIG(*) FROM core.dim_employee)),
        ('Currency dimension reconciliation',CONVERT(bigint,4),(SELECT COUNT_BIG(*) FROM core.dim_currency)),
        ('Date dimension reconciliation',CONVERT(bigint,DATEDIFF(day,@first,@last)+1),(SELECT COUNT_BIG(*) FROM core.dim_date))
    ) v(test_name,source_count,model_count);

    INSERT audit.dq_results
    SELECT 'Currency financial reconciliation',COUNT_BIG(*),'Critical',CASE WHEN COUNT_BIG(*)=0 THEN 'PASS' ELSE 'FAIL' END,
       'Exact row, net/gross/refund values and quantity parity per currency.'
    FROM audit.vw_reconciliation WHERE validation_status<>'PASS';

    INSERT audit.dq_results
    SELECT 'Currency coverage',ABS(COUNT_BIG(*)-4),'Critical',CASE WHEN COUNT_BIG(*)=4 THEN 'PASS' ELSE 'FAIL' END,NULL
    FROM audit.vw_reconciliation;

    INSERT audit.dq_results
    SELECT 'Fact foreign keys trusted',ABS(COUNT_BIG(*)-6),'Critical',CASE WHEN COUNT_BIG(*)=6 THEN 'PASS' ELSE 'FAIL' END,NULL
    FROM sys.foreign_keys WHERE parent_object_id=OBJECT_ID('core.fact_sales') AND is_disabled=0 AND is_not_trusted=0;

    DECLARE @pk_ok bit = CASE WHEN EXISTS(
       SELECT 1 FROM sys.key_constraints k
       JOIN sys.index_columns ic ON ic.object_id=k.parent_object_id AND ic.index_id=k.unique_index_id
       JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id
       WHERE k.parent_object_id=OBJECT_ID('core.fact_sales') AND k.type='PK'
          AND c.name='transaction_key' AND ic.key_ordinal=1
          AND 1=(SELECT COUNT(*) FROM sys.index_columns i2
                 WHERE i2.object_id=k.parent_object_id AND i2.index_id=k.unique_index_id AND i2.key_ordinal>0)
    ) THEN 1 ELSE 0 END;
    INSERT audit.dq_results VALUES ('Technical primary key',1-CONVERT(int,@pk_ok),'Critical',
       CASE WHEN @pk_ok=1 THEN 'PASS' ELSE 'FAIL' END,
       'Surrogate key enforces uniqueness; it is not a stable upstream business event ID.');

    IF EXISTS(SELECT 1 FROM audit.dq_results WHERE status='FAIL')
    BEGIN
       SELECT * FROM audit.dq_results ORDER BY status,test_name;
       THROW 50005,'Final reconciliation failed. No model committed.',1;
    END;

    COMMIT TRANSACTION;

    SELECT COUNT(*) AS total_tests,
        SUM(CASE WHEN status='PASS' THEN 1 ELSE 0 END) AS passed_tests,
        SUM(CASE WHEN status='REVIEW' THEN 1 ELSE 0 END) AS review_tests,
        SUM(CASE WHEN status='FAIL' THEN 1 ELSE 0 END) AS failed_tests
    FROM audit.dq_results;
    SELECT test_name,issue_count,severity,status,notes FROM audit.dq_results
    ORDER BY CASE status WHEN 'FAIL' THEN 1 WHEN 'REVIEW' THEN 2 ELSE 3 END,test_name;
    SELECT * FROM audit.vw_reconciliation ORDER BY currency_code;
    SELECT * FROM analytics.vw_executive_kpis ORDER BY currency_code;
    SELECT 'STAR SCHEMA AND ANALYTICS COMPLETED' AS status,
        @source_rows AS source_records,
        (SELECT COUNT_BIG(*) FROM core.fact_sales) AS fact_records,
        'PASS - model reconciled; REVIEW issues preserved in audit' AS validation_status;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    SELECT ERROR_NUMBER() AS error_number,ERROR_LINE() AS error_line,ERROR_MESSAGE() AS error_message;
    THROW;
END CATCH;
