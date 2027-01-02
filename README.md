# Global fashion retail

**Mohamed Magdy** · SQL Server · Power BI · DAX

**CNY net sales grew 33.32% in 2024, the fastest of four currency groups.**

[![Global fashion retail · Overview](previews/overview.png)](previews/overview.png)

<details>
<summary>Explore merchandise, customers and stores, returns</summary>

### Merchandise

[![Global fashion retail · Merchandise](previews/merchandise.png)](previews/merchandise.png)

### Customers and stores

[![Global fashion retail · Customers and stores](previews/customers-and-stores.png)](previews/customers-and-stores.png)

### Returns

[![Global fashion retail · Returns](previews/returns.png)](previews/returns.png)

</details>

## Key insights

- Across 6,416,827 transaction lines and 35 stores, year-over-year net sales also rose 7.27% in EUR, 5.71% in GBP and 5.04% in USD.
- December was the peak month in all four groups. March 2025 is incomplete.

## Business impact

Plan holiday stock by market using local unit demand and return rates. Keep sales in their native currencies until a common exchange-rate convention is established.

## Dataset & resources

[Find matching data on Kaggle](https://www.kaggle.com/datasets/ricgomes/global-fashion-retail-stores-dataset) · [Power BI layout](power-bi/report-pbir.zip)

Start with `transactions.csv` and the store and product lookups. The analysis used 6,416,827 lines across 35 stores. Compare sales within currencies and treat March 2025 as partial.

Select **Download** on Kaggle. Sign-in may be required. This listing is a reference for reproduction. The exact original download version is unconfirmed.

---

## Project files

- [dax/measures.dax](<dax/measures.dax>)
- [dax/validation.dax](<dax/validation.dax>)
- [sql/01-staging.sql](<sql/01-staging.sql>)
- [sql/02-warehouse.sql](<sql/02-warehouse.sql>)
- [sql/03-audit.sql](<sql/03-audit.sql>)

## Working with the code

The SQL scripts target SQL Server. Review schema names and input requirements in a separate development database before running any setup scripts. DAX definitions and checks depend on matching tables and relationships in Power BI.

This public edition contains selected analysis code. Source records, local connections, imported report files and query outputs are excluded. The scripts require the corresponding dataset and model to run.

## Power BI report layout

[Download the PBIR report definition](power-bi/report-pbir.zip) · 4 report pages · 218 visual definitions

This archive contains the report layout and field bindings. It excludes the semantic model, imported data, external images and custom branding. To render the visuals in Power BI Desktop, extract the archive and place a compatible model in a sibling folder named `fashion-retail.SemanticModel`. Open `definition.pbir` inside the report folder. The layout alone cannot display live values.

[View Mohamed Magdy’s portfolio](https://github.com/MohamedMagdy-MMD)
