# Data Dictionary | Hospital Readmission & Cost Efficiency Analysis

This document defines the table lineage, analytical grain, data types, and business rules for the three core datasets used in the **CareMetrics Analytics Initiative** pipeline (`July 2021 - June 2024` HRRP performance window).

## 1. Data Lineage & Grain Resolution Architecture

Because CMS inpatient payment logs (`costs_clean`) are grained by **Hospital + DRG Code** while HRRP readmission outcomes (`readmissions_clean`) are grained by **Hospital + Clinical Condition**, joining directly on facility ID creates a many-to-one Cartesian fan-out (`360,936` inflated rows). The T-SQL pipeline maps 22 DRG codes into 6 parent HRRP conditions and computes discharge-weighted payment averages prior to joining:

```text
cms_inpatient_2024.csv (145,879 raw DRG rows)       hrrp_readmissions.csv (18,330 raw measure rows)
          │                                                    │
          ▼ [6-Digit CCN Pad + >0 Payment/Discharge Filter]    ▼ [6-Digit ID Pad + Drop Null ERR]
costs_clean (145,879 Hospital × DRG rows)          readmissions_clean (11,720 valid ERR rows)
          │                                                    │
          ▼ [Map 22 DRG Codes → 6 HRRP Conditions]             │
costs_by_condition (Hospital × HRRP Condition) ◄───────────────┘
          │        [INNER JOIN on provider_ccn + condition]
          ▼
combined_master (10,032 Hospital × Condition Pairs | 2,705 Hospitals | 51 Jurisdictions)
```

| Dataset Name | Grain | Column Count | Row Count & Scope | 
| :--- | :--- | :---: | :--- | 
| **`costs_clean`** | One row per Hospital (`rndrng_prvdr_ccn`) × DRG Code (`drg_cd`) | 15 | `145,879` rows across U.S. inpatient providers | 
| **`readmissions_clean`** | One row per Hospital (`facility_id`) × HRRP Measure (`measure_name`) | 12 | `11,720` rows with valid `excess_readmission_ratio` | 
| **`combined_master`** | One row per Hospital (`provider_ccn`) × HRRP Condition (`condition`) | 20 | `10,032` pairs (`2,705` hospitals, `51` jurisdictions) | 

## 2. Table Specifications

### 2.1 `costs_clean` *(Audited CMS Inpatient Utilization & Payment Table)*

* **Grain:** One row per Hospital (`rndrng_prvdr_ccn`) × Severity-Tiered DRG Code (`drg_cd`).
* **Purpose:** Standardized CMS inpatient utilization and Medicare payment table with 6-digit zero-padded CCNs and positive payment/discharge validation.

| Column Name | Data Type | Nullable | Description | Example | 
| :--- | :--- | :---: | :--- | :--- | 
| **`rndrng_prvdr_ccn`** | `VARCHAR(6)` | No | Zero-padded 6-digit CMS Certification Number uniquely identifying the rendering hospital. | `010001` | 
| **`rndrng_prvdr_org_name`** | `VARCHAR` | No | Official hospital organization name. | `Southeast Health Medical Center` | 
| **`rndrng_prvdr_city`** | `VARCHAR` | No | City where the hospital is located. | `Dothan` | 
| **`rndrng_prvdr_st`** | `VARCHAR` | No | Street address of the hospital facility. | `1108 Ross Clark Circle` | 
| **`rndrng_prvdr_state_fips`** | `INT` | No | Two-digit Federal Information Processing Standards (FIPS) state code. | `1` | 
| **`rndrng_prvdr_zip5`** | `INT` | No | Five-digit postal ZIP code of the hospital facility. | `36301` | 
| **`rndrng_prvdr_state_abrvtn`** | `VARCHAR(2)` | No | Two-letter U.S. state or territory abbreviation. | `AL` | 
| **`rndrng_prvdr_ruca`** | `FLOAT` | No | Rural-Urban Commuting Area (RUCA) geographic classification code. | `2.0` | 
| **`rndrng_prvdr_ruca_desc`** | `VARCHAR` | No | Text description of the facility's urban/rural RUCA classification. | `Metropolitan area high commuting` | 
| **`drg_cd`** | `INT` | No | Medicare Severity Diagnosis Related Group (MS-DRG) procedure/condition code. | `291` | 
| **`drg_desc`** | `VARCHAR` | No | Clinical description and complication/comorbidity tier of the MS-DRG code. | `HEART FAILURE & SHOCK W MCC` | 
| **`tot_dschrgs`** | `INT` | No | Total Medicare fee-for-service inpatient discharges billed under the DRG. | `312` | 
| **`avg_submtd_cvrd_chrg`** | `FLOAT` | No | Mean gross hospital charges submitted to Medicare per discharge (`USD`). | `42150.80` | 
| **`avg_tot_pymt_amt`** | `FLOAT` | No | Mean total reimbursement per discharge (Medicare + beneficiary + third-party `USD`). | `11840.25` | 
| **`avg_mdcr_pymt_amt`** | `FLOAT` | No | Mean Medicare program payment per discharge (`USD`). | `10420.50` | 

### 2.2 `readmissions_clean` *(Filtered CMS HRRP Readmission Performance Table)*

* **Grain:** One row per Hospital (`facility_id`) × HRRP Condition Measure (`measure_name`).
* **Purpose:** Retains all hospital-condition records with a valid `excess_readmission_ratio` while preserving rows where `number_of_discharges` was suppressed (`<25` cases) by CMS for patient privacy.

| Column Name | Data Type | Nullable | Description | Example | 
| :--- | :--- | :---: | :--- | :--- | 
| **`facility_name`** | `VARCHAR` | No | Official hospital facility name reported in CMS HRRP files. | `SOUTHEAST HEALTH MEDICAL CENTER` | 
| **`facility_id`** | `VARCHAR(6)` | No | Zero-padded 6-digit CMS Certification Number (`CCN`). | `010001` | 
| **`state`** | `VARCHAR(2)` | No | Two-letter U.S. state or territory abbreviation. | `AL` | 
| **`measure_name`** | `VARCHAR` | No | CMS HRRP 30-day readmission measure identifier (e.g., `READM-30-HF-HRRP`). | `READM-30-HF-HRRP` | 
| **`number_of_discharges`** | `FLOAT` | Yes | Eligible HRRP cohort discharges (`NULL` where CMS suppressed counts `<25`). | `507.0` | 
| **`footnote`** | `FLOAT` | Yes | CMS data-suppression or reporting footnote code. | `5.0` | 
| **`excess_readmission_ratio`** | `FLOAT` | No | Ratio of predicted to expected readmissions (`> 1.0000` triggers CMS penalty). | `0.9871` | 
| **`predicted_readmission_rate`** | `FLOAT` | No | Hospital's risk-standardized 30-day readmission rate (`%`). | `16.8` | 
| **`expected_readmission_rate`** | `FLOAT` | No | National expected 30-day readmission rate for an equivalent patient mix (`%`). | `17.0` | 
| **`number_of_readmissions`** | `VARCHAR` / `FLOAT` | Yes | Observed count of 30-day readmissions (`'Too Few to Report'` when suppressed). | `85` | 
| **`start_date`** | `DATE` | No | Start date of the 3-year HRRP measurement period (`2021-07-01`). | `2021-07-01` | 
| **`end_date`** | `DATE` | No | End date of the 3-year HRRP measurement period (`2024-06-30`). | `2024-06-30` | 

### 2.3 `combined_master` *(Joined Hospital-Condition Cost & Readmission Master Table)*

* **Grain:** One row per Hospital (`provider_ccn`) × HRRP Condition (`condition`) (`10,032` rows across `2,705` hospitals).
* **Purpose:** Unified analytical table powering SQL benchmarking and the 3-page Power BI Executive Dashboard.

| Column Name | Data Type | Formula / Logic | Description | Example | 
| :--- | :--- | :--- | :--- | :--- | 
| **`provider_condition_key`** | `VARCHAR(100)` | `provider_ccn + '_' + condition` | Composite primary key uniquely identifying each hospital-condition pair. | `010001_Heart Failure` | 
| **`provider_ccn`** | `VARCHAR(6)` | Zero-padded `rndrng_prvdr_ccn` | Unique 6-digit Medicare facility identifier. | `010001` | 
| **`provider_name`** | `VARCHAR` | `rndrng_prvdr_org_name` | Hospital organization name. | `Southeast Health Medical Center` | 
| **`state`** | `VARCHAR(2)` | `rndrng_prvdr_state_abrvtn` | U.S. state or territory abbreviation (`51` jurisdictions). | `AL` | 
| **`city`** | `VARCHAR` | `rndrng_prvdr_city` | City where the hospital is located. | `Dothan` | 
| **`condition`** | `VARCHAR` | Mapped from `drg_cd` & `measure_name` | Standardized clinical condition (`Heart Failure`, `Pneumonia`, `COPD`, `Heart Attack (AMI)`, `Coronary Artery Bypass (CABG)`, `Hip & Knee Replacement`). | `Heart Failure` | 
| **`condition_discharges`** | `INT` | `SUM(tot_dschrgs)` | Total Medicare fee-for-service discharges summed across severity-tiered DRGs for the condition. | `645` | 
| **`avg_medicare_payment`** | `FLOAT` | `SUM(avg_mdcr_pymt_amt * tot_dschrgs) / SUM(tot_dschrgs)` | Discharge-weighted average Medicare payment per stay (`USD`). | `10214.35` | 
| **`avg_total_payment`** | `FLOAT` | `SUM(avg_tot_pymt_amt * tot_dschrgs) / SUM(tot_dschrgs)` | Discharge-weighted average total payment (Medicare + beneficiary + third-party `USD`). | `11620.80` | 
| **`excess_readmission_ratio`** | `FLOAT` | `predicted_readmission_rate / expected_readmission_rate` | Risk-adjusted CMS penalty metric (`> 1.0000` indicates excess readmissions). | `1.1450` | 
| **`predicted_readmission_rate`** | `FLOAT` | From `readmissions_clean` | Hospital's risk-standardized 30-day readmission rate (`%`). | `24.0` | 
| **`number_of_readmissions`** | `VARCHAR` / `FLOAT` | From `readmissions_clean` | Observed 30-day readmission count within the HRRP reporting window. | `847` | 
| **`expected_readmission_rate`** | `FLOAT` | From `readmissions_clean` | CMS benchmark readmission rate adjusted for patient severity (`%`). | `21.0` | 
| **`hrrp_discharges`** | `FLOAT` | `number_of_discharges` | Condition-specific HRRP cohort discharges (`NULL` if `<25` cases). | `3487.0` | 
| **`discharge_data_status`** | `VARCHAR(20)` | `'Suppressed'` if `hrrp_discharges IS NULL` else `'Available'` | Data-audit flag separating privacy-suppressed cohorts from reportable volumes. | `Available` | 
| **`cost_outcome_index`** | `FLOAT` | `ROUND(avg_medicare_payment * excess_readmission_ratio, 2)` | Financial-clinical risk score penalizing hospitals with both high payment and high `ERR`. | `11695.43` | 
| **`avoidable_readmissions_count`** | `INT` | `ROUND(((predicted - expected) / 100.0) * hrrp_discharges, 0)` | Estimated excess readmissions above CMS expectation (`0` when `ERR <= 1.0`; `NULL` if volume suppressed). | `106` | 

## 3. Data Hygiene & Governance Rules

1. **6-Digit CMS Certification Number (CCN) Restoration:** Restored leading zeros (`zfill(6)`) on `rndrng_prvdr_ccn` and `facility_id` after `pandas` integer ingestion stripped leading zeros (`010001` → `10001`), preventing join mismatches across states with leading-zero FIPS prefixes (e.g., `AL`, `AK`, `AZ`, `AR`, `CA`, `CO`, `CT`).
2. **Privacy-Aware Null Retention:** Retained `3,683` rows in `readmissions_clean` where `number_of_discharges` was suppressed (`<25` cases) because their `excess_readmission_ratio` remained valid and measurable, while dropping `6,610` rows where `ERR` itself was suppressed.
3. **DRG-to-Condition Grain Aggregation:** Grouped 22 relevant MS-DRG codes into their 6 parent HRRP conditions using discharge-weighted averages (`SUM(payment * discharges) / SUM(discharges)`) prior to joining, preventing a 36× row explosion (`360,936` rows) and preserving exact financial totals.
4. **Denominator Alignment:** Calculated `avoidable_readmissions_count` strictly against `hrrp_discharges` (the exact cohort from which `predicted` and `expected` rates were modeled) rather than `condition_discharges`.