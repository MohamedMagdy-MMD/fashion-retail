-- Optional setup for a NEW, empty SQL Server database. Never rerun on existing staging.
USE [fashion_retail_intelligence_db];
GO
SET XACT_ABORT ON;
BEGIN TRY
 BEGIN TRANSACTION;
 IF SCHEMA_ID('staging') IS NULL EXEC('CREATE SCHEMA staging');
 CREATE TABLE staging.raw_customers(
 customer_id bigint,customer_name nvarchar(255),email nvarchar(500),telephone nvarchar(100),
 city nvarchar(255),country nvarchar(150),gender nvarchar(30),date_of_birth nvarchar(30),job_title nvarchar(500));
 CREATE TABLE staging.raw_products(
 product_id bigint,category nvarchar(150),sub_category nvarchar(255),
 description_pt nvarchar(max),description_de nvarchar(max),description_fr nvarchar(max),
 description_es nvarchar(max),description_en nvarchar(max),description_zh nvarchar(max),
 color nvarchar(150),sizes nvarchar(255),production_cost decimal(18,4));
 CREATE TABLE staging.raw_stores(
 store_id bigint,country nvarchar(150),city nvarchar(150),store_name nvarchar(255),
 number_of_employees int,zip_code nvarchar(50),latitude decimal(12,8),longitude decimal(12,8));
 CREATE TABLE staging.raw_employees(
 employee_id bigint,store_id bigint,employee_name nvarchar(255),position nvarchar(255));
 CREATE TABLE staging.raw_discounts(
 start_date date,end_date date,discount decimal(10,6),description nvarchar(max),category nvarchar(150),sub_category nvarchar(255));
 CREATE TABLE staging.raw_transactions(
 invoice_id varchar(100),line_number int,customer_id bigint,product_id bigint,size nvarchar(100),color nvarchar(150),
 unit_price decimal(18,4),quantity int,transaction_date datetime2(0),discount decimal(10,6),line_total decimal(18,4),
 store_id bigint,employee_id bigint,currency varchar(10),currency_symbol nvarchar(20),sku nvarchar(255),
 transaction_type varchar(30),payment_method nvarchar(100),invoice_total decimal(18,4));
 COMMIT;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK;
 THROW;
END CATCH;
