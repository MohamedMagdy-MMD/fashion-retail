# Global fashion retail

**Mohamed Magdy** · SQL Server · Power BI · DAX

Across 6,416,827 transaction lines, which stores drive growth and where are markdowns concentrated? Currency-specific checks keep sales and refunds comparable.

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
