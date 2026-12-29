# AWS Academy Data Engineering Capstone: Fishing Data Lake

Goal

Build a small data lake so analysts can report on fishing in the open seas, using three *Sea Around Us* files (yearly catches from 1950 to 2018):

**CSV → Parquet (pandas) → Amazon S3 → AWS Glue crawler → Amazon Athena (SQL and views)**

| Resource | Name |
|---|---|
| Region | `us-east-1` |
| Buckets | `data-source-38607`, `query-results-38607` |
| Glue database / crawler | `fishdb` / `fishcrawler` (role `CapstoneGlueRole`, on demand) |
| Table | `fishdb.data_source_38607` |
| Views | `challenge`, `mackerelscatch` |

| File | Contents | Rows |
|---|---|---|
| `SAU-GLOBAL-1-v48-0` | All high seas, 9 columns | 561,675 |
| `SAU-HighSeas-71-v48-0` | "Pacific, Western Central" high seas only, 15 columns | 26,720 |
| `SAU-EEZ-242-v48-0` | Fiji's Exclusive Economic Zone (EEZ, the waters within 200 nautical miles of its coast), 17 columns | 27,049 |

Everything was done with the AWS CLI v2 from a local terminal, not the lab IDE.

---

## Task 1: Environment

`CapstoneGlueRole` can only be used by `glue.amazonaws.com`. It has the policies `AWSGlueServiceRole`, `AmazonS3FullAccess` and `AmazonAthenaFullAccess`.

```bash
aws iam list-attached-role-policies --role-name CapstoneGlueRole
aws s3api create-bucket --bucket data-source-38607   --region us-east-1
aws s3api create-bucket --bucket query-results-38607 --region us-east-1

B=https://aws-tc-largeobjects.s3.us-west-2.amazonaws.com/CUR-TF-200-ACDENG-1-91570/lab-capstone/s3
for f in SAU-GLOBAL-1-v48-0 SAU-HighSeas-71-v48-0 SAU-EEZ-242-v48-0; do curl -O $B/$f.csv; done
head -6 SAU-GLOBAL-1-v48-0.csv
wc -l SAU-GLOBAL-1-v48-0.csv            # 561675, as the lab says
python3 -m pip install --user pandas pyarrow fastparquet
```
```python
import pandas as pd
df = pd.read_csv('SAU-GLOBAL-1-v48-0.csv')
df.to_parquet('SAU-GLOBAL-1-v48-0.parquet')
```
```bash
aws s3 cp SAU-GLOBAL-1-v48-0.parquet s3://data-source-38607/
```

The global file's columns are `year, fishing_entity` (the country), `fishing_sector, catch_type, reporting_status, gear_type, end_use_type, tonnes` and `landed_value` (value in 2010 US dollars). Parquet shrank the file from 63 MB to 9.2 MB. It stores data by column and compresses it, so Athena reads, and charges for, much less.

---

## Task 2: Crawler and Athena

The HighSeas file was converted and uploaded the same way. It has 6 extra columns: `area_name, area_type, scientific_name, common_name, functional_group, commercial_group`.

```bash
aws glue create-database --database-input Name=fishdb
aws glue create-crawler --name fishcrawler \
  --role arn:aws:iam::760065235711:role/CapstoneGlueRole --database-name fishdb \
  --targets '{"S3Targets":[{"Path":"s3://data-source-38607/"}]}'   # no schedule = on demand
aws glue start-crawler --name fishcrawler
aws athena update-work-group --work-group primary \
  --configuration-updates 'ResultConfigurationUpdates={OutputLocation=s3://query-results-38607/}'
```

The crawler created **one** table, `data_source_38607`, with 15 columns. Glue named it after the bucket, merged both files because their columns are compatible, and detected the types correctly: `year` is `bigint`, `tonnes` and `landed_value` are `double`. The last command is the CLI version of Athena → Settings → set the query result location.

Queries were run with `athena_query.sh`. It starts the query, waits for it to finish, and prints the result.

### Q1: distinct areas

```sql
SELECT DISTINCT area_name FROM fishdb.data_source_38607;
```

**Result:** `Pacific, Western Central` and `NULL`.

HighSeas rows have the area name. Global rows are NULL because that file has no `area_name` column. The query scanned only 134 bytes, because Parquet lets Athena read just one column.

### Q2: Fiji in Pacific, Western Central (`<FMI_1>` = the table, `<FMI_2>` = 2000)

```sql
SELECT year, fishing_entity AS Country, CAST(CAST(SUM(landed_value) AS DOUBLE) AS DECIMAL(38,2)) AS ValuePacificWCSeasCatch
FROM fishdb.data_source_38607
WHERE area_name LIKE '%Pacific%' and fishing_entity='Fiji' AND year > 2000
GROUP BY year, fishing_entity
ORDER By year
```

**Result:** 18 rows (2001–2018), from $2.94M (2007) to $14.51M (2009).

This is the total value of Fiji's catch in this one high seas area each year, and it changes a lot from year to year. The `CAST` only formats the number as dollars and cents.

### Q3: Challenge, all high seas, saved as view `challenge`

```sql
CREATE VIEW fishdb.challenge AS
SELECT year, fishing_entity AS Country, CAST(CAST(SUM(landed_value) AS DOUBLE) AS DECIMAL(38,2)) AS ValueAllHighSeasCatch
FROM fishdb.data_source_38607
WHERE area_name IS NULL AND fishing_entity='Fiji' AND year > 2000
GROUP BY year, fishing_entity
ORDER By year
```

**Result:** $61.9M (2013) to $73.7M (2017). For example, 2001 is $65,491,257.47.

`area_name IS NULL` selects the global rows, which cover **all** high seas. Fiji's high-seas catch is steady at about $62–74M a year, and Pacific, Western Central is only 5–20% of it. A view is a saved query, not a copy of the data.

---

## Task 3: Adding the EEZ file

The EEZ file says `fish_name` instead of `common_name` and `country` instead of `fishing_entity`. It also adds `data_layer` and `uncertainty_score`.

```bash
cp SAU-EEZ-242-v48-0.csv SAU-EEZ-242-v48-0-old.csv
```
```python
import pandas as pd
df = pd.read_csv('SAU-EEZ-242-v48-0-old.csv')
print(df.head(1))
df.rename(columns = {"fish_name": "common_name", "country": "fishing_entity"}, inplace = True)
print(df.head(1))
df.to_csv('SAU-EEZ-242-v48-0.csv', header=True, index=False)
df.to_parquet('SAU-EEZ-242-v48-0.parquet')
```
```bash
aws s3 cp SAU-EEZ-242-v48-0.parquet s3://data-source-38607/
aws glue start-crawler --name fishcrawler
```

The crawler updated the same table, which now has 17 columns and no `fish_name` or `country` column. The rename worked.

### Q4: distinct areas again

The same query as Q1 now returns **3** rows: `Fiji`, `Pacific, Western Central` and `NULL`, one per source file.

### Q5–Q7: Fiji open seas, EEZ, and both

```sql
SELECT year, fishing_entity AS Country, CAST(CAST(SUM(landed_value) AS DOUBLE) AS DECIMAL(38,2)) AS ValueOpenSeasCatch
FROM fishdb.data_source_38607
WHERE area_name IS NULL AND fishing_entity='Fiji' AND year > 2000
GROUP BY year, fishing_entity ORDER By year
-- Q6: alias ValueEEZCatch,            WHERE area_name LIKE '%Fiji%' AND fishing_entity='Fiji' AND year > 2000
-- Q7: alias ValueEEZAndOpenSeasCatch, WHERE (area_name LIKE '%Fiji%' OR area_name IS NULL) AND fishing_entity='Fiji' AND year > 2000
```

| Year | Open seas | EEZ | Both |
|---|---|---|---|
| 2001 | 65,491,257.47 | 62,488,719.36 | 127,979,976.82 |
| 2002 | 65,192,359.59 | 53,703,834.33 | 118,896,193.92 |
| 2007 | 67,452,422.63 | 86,802,407.18 | 154,254,829.81 |
| 2013 | 61,889,373.46 | 50,166,499.71 | 112,055,873.17 |
| 2018 | 67,238,710.63 | 64,287,060.96 | 131,525,771.59 |

- **Open seas** is identical to `challenge`, so adding the EEZ file did not change it, which is correct.
- **EEZ** is Fiji's catch in its own waters, about $50–87M a year. It only matches because of the rename.
- **Both** is about $112–154M a year. Fiji earns roughly half of its catch value at home and half on the high seas.
- **The lab's check passes:** open seas + EEZ = both, for all 18 years. Five years differ by ±$0.01 because each query rounds its own total to cents.

### Q8: view `MackerelsCatch`

```sql
CREATE OR REPLACE VIEW fishdb.MackerelsCatch AS
SELECT year, area_name AS WhereCaught, fishing_entity as Country, SUM(tonnes) AS TotalWeight
FROM fishdb.data_source_38607
WHERE common_name LIKE '%Mackerels%' AND year > 2014
GROUP BY year, area_name, fishing_entity, tonnes
ORDER BY tonnes DESC
```

**Result:** 222 rows, stored as `mackerelscatch`. The top rows are the USA in Pacific, Western Central (859.5 t in 2015) and Fiji in its EEZ (about 650 t).

The view holds mackerel, tuna and bonito catches from 2015 to 2018. Only HighSeas and EEZ rows appear, because the global file has no `common_name` column. Because `tonnes` is in the `GROUP BY`, separate catch records are **not** added together.

### Q9: biggest mackerel catch by year and country

```sql
SELECT year, Country, MAX(TotalWeight) AS Weight
FROM fishdb.mackerelscatch
GROUP BY year, Country
ORDER BY year, Weight DESC;
```

**Result:** about 20 countries a year. The USA is #1 in 2015, 2016 and 2018 (610–860 t) and Fiji is #1 in 2017 (650 t). Indonesia, Viet Nam, Taiwan, Japan and China follow at 57–155 t, and small islands like Samoa catch only a few tonnes.

`Weight` is each country's **largest single record**, not its yearly total. Extra query C corrects this.

### Q10: China

```sql
SELECT * FROM "fishdb"."mackerelscatch"
where country in ('China')
```

**Result:** 16 rows.

China's largest records are on the Pacific, Western Central high seas (96.4 t in 2017), which is more than in Fiji's EEZ (77.2 t in 2017). Its catch grew from 2015 to 2017. Rows under 0.1 t are small separate records.

---

## Extra queries

### A. Who fishes in Fiji's waters? (2001–2018)

```sql
SELECT fishing_entity AS Country,
  CAST(CAST(SUM(landed_value) AS DOUBLE) AS DECIMAL(38,2)) AS ValueSince2001,
  ROUND(100.0 * SUM(landed_value) / SUM(SUM(landed_value)) OVER (), 2) AS PctOfEEZValue
FROM fishdb.data_source_38607
WHERE area_name = 'Fiji' AND year > 2000
GROUP BY fishing_entity
ORDER BY SUM(landed_value) DESC
LIMIT 10
```

| Country | Value (USD) | % |
|---|---|---|
| Japan | 7,663,950,926.05 | 60.94 |
| Taiwan | 1,245,496,979.66 | 9.90 |
| Fiji | 1,156,695,352.55 | 9.20 |
| China | 1,054,715,716.78 | 8.39 |
| Korea (South) | 383,693,115.89 | 3.05 |
| USA | 285,305,963.51 | 2.27 |
| Papua New Guinea | 212,308,832.31 | 1.69 |
| Vanuatu | 162,457,995.94 | 1.29 |
| Australia | 114,563,164.64 | 0.91 |
| Unknown Fishing Country | 75,760,721.07 | 0.60 |

**Fiji takes only about 9% of the value caught in its own waters.** Japan takes 61% ($7.7 billion), and foreign fleets together take about 91%. `SUM(...) OVER ()` is a window function that totals the whole EEZ, so each country's share can be calculated.

### B. Unreported high-seas catch by decade

```sql
SELECT (year / 10) * 10 AS Decade,
  ROUND(SUM(tonnes) / 1e6, 2) AS TotalMillionTonnes,
  ROUND(SUM(CASE WHEN reporting_status = 'Unreported' THEN tonnes ELSE 0 END) / 1e6, 2) AS UnreportedMillionTonnes,
  ROUND(100.0 * SUM(CASE WHEN reporting_status = 'Unreported' THEN tonnes ELSE 0 END) / SUM(tonnes), 1) AS PctUnreported
FROM fishdb.data_source_38607
WHERE area_name IS NULL
GROUP BY (year / 10) * 10
ORDER BY Decade
```

| Decade | Total (Mt) | Unreported (Mt) | % |
|---|---|---|---|
| 1950s | 366.99 | 138.37 | 37.7 |
| 1960s | 672.89 | 241.98 | 36.0 |
| 1970s | 873.15 | 297.68 | 34.1 |
| 1980s | 1,046.81 | 342.84 | 32.8 |
| 1990s | 1,174.09 | 382.17 | 32.6 |
| 2000s | 1,144.61 | 341.86 | 29.9 |
| 2010s (2010–2018) | 974.61 | 256.97 | 26.4 |

Mt means million tonnes.

High-seas catch grew until the 1990s and then fell. A quarter to a third of it was never officially reported; *Sea Around Us* estimated those amounts. The unreported share dropped from 38% to 26%, so reporting is improving, but much open-sea fishing is still invisible. `(year / 10) * 10` uses integer division to turn a year into its decade (1987 → 1980).

### C. True mackerel totals (top 5 per year)

```sql
SELECT year, Country, TotalTonnes, Records FROM (
  SELECT year, fishing_entity AS Country,
    ROUND(SUM(tonnes), 1) AS TotalTonnes, COUNT(*) AS Records,
    RANK() OVER (PARTITION BY year ORDER BY SUM(tonnes) DESC) AS rnk
  FROM fishdb.data_source_38607
  WHERE common_name LIKE '%Mackerels%' AND year > 2014
  GROUP BY year, fishing_entity)
WHERE rnk <= 5
ORDER BY year, TotalTonnes DESC
```

| Year | #1 | #2 | #3 | #4 | #5 |
|---|---|---|---|---|---|
| 2015 | Fiji 2,014.1 | USA 877.2 | Viet Nam 170.0 | Indonesia 169.7 | Japan 154.4 |
| 2016 | Fiji 1,996.9 | USA 772.6 | Indonesia 212.7 | Viet Nam 202.4 | Japan 156.0 |
| 2017 | Fiji 2,043.1 | USA 632.1 | Taiwan 234.9 | Viet Nam 234.6 | Indonesia 179.5 |
| 2018 | Fiji 2,034.4 | USA 854.3 | Viet Nam 251.8 | Indonesia 221.7 | Japan 207.3 |

(tonnes per year)

Adding up **all** records changes the ranking. **Fiji is #1 every year with about 2,000 t**, more than twice the USA. Fiji's catch is split into 10 smaller records, while the USA has 4 larger ones, so Q9's `MAX` made the USA look bigger. For real totals, use `SUM` without grouping by the measure itself.

---

## Summary

Three differently shaped CSV files were cleaned, converted to Parquet and stored in S3. One Glue crawler made them a single table, and Athena answered every question with SQL while scanning under 5 MB per query. The consistency check (open seas + EEZ = total) passed for every year.

The extra queries show three things: foreign fleets take most of the value from Fiji's waters, about a quarter of high-seas catch is unreported, and Fiji is the region's largest mackerel catcher.

