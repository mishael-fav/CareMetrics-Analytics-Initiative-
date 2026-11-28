# Hospital Readmission & Cost Efficiency Analysis | CareMetrics Analytics Initiative

**Project type:** Volunteer healthcare data analytics engagement

**Reporting scope:** CMS Medicare Inpatient Utilization & Payment Data + CMS Hospital Readmissions Reduction Program (HRRP; `10,032` hospital-condition pairs across `2,705` U.S. hospitals and `51` jurisdictions; HRRP window July 2021 - June 2024)

**Business context:** Evaluating 30-day excess hospital readmission burdens across six CMS-tracked conditions and testing whether higher Medicare reimbursement buys better clinical outcomes

[CareMetrics SQL Pipeline](CareMetrics_Final.sql) | [Data Acquisition & Audit Notebook](CareMetrics_Analytics_Initiative_Project.ipynb) | [Power BI Executive Dashboard](hrrp_dashboard.pdf) | [Data Dictionary](caremetrics_data_dictionary.md)

## Table of Contents

* [1. Project Overview](#1-project-overview)
* [2. Business Problem & Analytical Scope](#2-business-problem--analytical-scope)
* [3. Dataset Overview & Data Dictionary](#3-dataset-overview--data-dictionary)
* [4. Executive Summary](#4-executive-summary)
* [5. Exploratory Analysis & Diagnostic Findings](#5-exploratory-analysis--diagnostic-findings)
  * [5.1 Condition-Level Readmission Burden (Severity vs. Penalty Breadth)](#51-condition-level-readmission-burden-severity-vs-penalty-breadth)
  * [5.2 Hospital-Level Outliers & Volume-Adjusted Patient Impact](#52-hospital-level-outliers--volume-adjusted-patient-impact)
  * [5.3 Geographic & Multi-Condition Systemic Clustering](#53-geographic--multi-condition-systemic-clustering)
  * [5.4 Cost vs. Outcome Efficiency Matrix (Does Spending Buy Better Outcomes?)](#54-cost-vs-outcome-efficiency-matrix-does-spending-buy-better-outcomes)
* [6. Recommendations & Business Implications](#6-recommendations--business-implications)
* [7. Limitations & Further Investigation](#7-limitations--further-investigation)
* [8. Project Files & Deliverables](#8-project-files--deliverables)

---

## 1. Project Overview

Under the Centers for Medicare & Medicaid Services (CMS) Diagnosis Related Group (DRG) payment model, hospitals receive a fixed reimbursement per discharge regardless of length of stay, creating financial pressure for early discharge. When patients return within 30 days, CMS pays twice for the same episode of care and penalizes underperforming hospitals under the **Hospital Readmissions Reduction Program (HRRP)** whenever their **Excess Readmission Ratio (ERR)** exceeds `1.0000`.

This investigation combines **Python (`pandas`, `numpy`)** for data auditing and privacy-suppression handling, **T-SQL** for resolving DRG-to-condition grain mismatches and benchmarking hospital performance, and a **3-page Power BI Executive Dashboard** to isolate where avoidable readmissions cluster and whether higher Medicare spending actually improves patient outcomes.

[Back to Table of Contents](#table-of-contents)

---

## 2. Business Problem & Analytical Scope

CareMetrics Analytics Initiative partnered with clinical operations stakeholders to answer two interconnected operational and financial questions across **10,032 hospital-condition pairs** (`2,705` hospitals, `4,861` penalized facility-condition records, and **11,964 estimated avoidable readmissions**):

| Diagnostic Question | Key Metric in Dataset | Analytical Objective |
| :--- | :--- | :--- |
| **1. Condition & Hospital Burden** | **48.45% penalized records (`4,861 / 10,032`)** | Identify which of the 6 HRRP conditions and which individual facilities drive the highest penalty exposure and absolute avoidable readmission counts |
| **2. Systemic Repeat Offenders** | **Multi-condition ERR > 1.0 (`4-6` conditions)** | Distinguish isolated procedure outliers from hospitals failing across multiple clinical service lines simultaneously |
| **3. Geographic Concentration** | **MA (`1.0350` ERR) vs. UT/ID (`~0.94` ERR)** | Determine whether elevated readmissions reflect isolated hospital issues or regional transitional-care gaps |
| **4. Cost vs. Outcome Efficiency** | **Pearson $r = -0.0313$ ($p = 0.0017$)** | Test whether higher average Medicare payment per discharge correlates with lower 30-day excess readmission rates |

**Scope Boundary:** Because CMS public files report risk-adjusted hospital-condition ratios (`ERR`) and Medicare DRG payment averages without patient-level electronic health records (EHR), socioeconomic factors, or post-acute nursing staffing logs, this analysis diagnoses **observed hospital-level readmission patterns and cost-outcome efficiency** rather than clinical root causes inside individual wards.

[Back to Table of Contents](#table-of-contents)

---

## 3. Dataset Overview & Data Dictionary

### Data Lineage & Grain Resolution Architecture

A critical engineering challenge in combining CMS datasets is a **many-to-one grain mismatch**: `costs_clean` is grained at **Hospital + DRG Code** (severity-tiered procedure codes), whereas `readmissions_clean` is grained at **Hospital + HRRP Condition** (one risk-adjusted `ERR` per clinical condition). Joining directly on facility ID would cause a Cartesian fan-out (`360,936` inflated rows). To preserve mathematical integrity, DRG codes were mapped to their parent HRRP conditions and discharge-weighted before joining:

```text
cms_inpatient_2024.csv (145,879 DRG rows)          hrrp_readmissions.csv (18,330 measure rows)
          │                                                    │
          ▼ [6-Digit CCN Pad + >0 Payment/Discharge Filter]    ▼ [6-Digit ID Pad + Drop Null ERR]
costs_clean (Hospital × DRG Code)                  readmissions_clean (11,720 valid ERR rows)
          │                                                    │
          ▼ [Map 22 DRG Codes → 6 HRRP Conditions]             │
costs_by_condition (Hospital × HRRP Condition) ◄───────────────┘
          │        [INNER JOIN on provider_ccn + condition]
          ▼
combined_master (10,032 Hospital × Condition Pairs | 2,705 Hospitals | 51 Jurisdictions)
```

| Dataset Name | Grain | Rows / Scope | Analytical Role |
| :--- | :--- | :--- | :--- |
| **`costs_clean`** | One row per Hospital (`rndrng_prvdr_ccn`) × DRG Code (`drg_cd`) | `145,879` rows (`15` columns) | Audited CMS inpatient utilization and Medicare payment table with 6-digit zero-padded CCNs and non-zero payment/discharge validation. |
| **`readmissions_clean`** | One row per Hospital (`facility_id`) × HRRP Measure (`measure_name`) | `11,720` rows (`12` columns) | Filtered CMS HRRP table retaining all rows with valid `excess_readmission_ratio` while preserving CMS-suppressed discharge counts (`<25` cases). |
| **`combined_master`** | One row per Hospital (`provider_ccn`) × HRRP Condition (`condition`) | `10,032` rows (`20` columns) | Master analytical table joining discharge-weighted Medicare payments with HRRP readmission metrics, `cost_outcome_index`, and `avoidable_readmissions_count`. |

### Data Dictionary (`combined_master` Master Analytical Table)

*(For complete column definitions of `costs_clean` and `readmissions_clean`, see [DATA_DICTIONARY.md](caremetrics_data_dictionary.md).)*

| Column Name | Data Type | Formula / Source Logic | Description |
| :--- | :--- | :--- | :--- |
| **`provider_condition_key`** | `VARCHAR` | `provider_ccn + '_' + condition` | Composite primary key uniquely identifying each hospital-condition evaluation. |
| **`provider_ccn`** | `VARCHAR(6)` | Zero-padded 6-digit CMS Certification Number | Unique Medicare facility identifier (`010001` format). |
| **`provider_name`** | `VARCHAR` | `rndrng_prvdr_org_name` | Official hospital organization name. |
| **`state` / `city`** | `VARCHAR` | `rndrng_prvdr_state_abrvtn` / `city` | U.S. state/territory abbreviation (`51` jurisdictions) and city. |
| **`condition`** | `VARCHAR` | Mapped from `drg_cd` & `measure_name` | One of 6 CMS HRRP conditions: `Heart Failure`, `Pneumonia`, `COPD`, `Heart Attack (AMI)`, `Coronary Artery Bypass (CABG)`, or `Hip & Knee Replacement`. |
| **`condition_discharges`** | `INT` | `SUM(tot_dschrgs)` across mapped DRGs | Total Medicare fee-for-service inpatient discharges for the condition in the inpatient cost file. |
| **`hrrp_discharges`** | `FLOAT` | `number_of_discharges` (`readmissions_clean`) | Condition-specific HRRP cohort discharge volume (`NULL` where CMS suppressed counts `<25` for privacy). |
| **`discharge_data_status`** | `VARCHAR` | `'Suppressed'` if `hrrp_discharges IS NULL` | Audit flag distinguishing suppressed low-volume cohorts from reportable discharge counts (`Available`). |
| **`avg_medicare_payment`** | `FLOAT` | `SUM(avg_mdcr_pymt_amt * tot_dschrgs) / SUM(tot_dschrgs)` | Discharge-weighted average Medicare reimbursement per stay across severity-tiered DRGs. |
| **`avg_total_payment`** | `FLOAT` | `SUM(avg_tot_pymt_amt * tot_dschrgs) / SUM(tot_dschrgs)` | Discharge-weighted average total payment (Medicare + beneficiary copay/deductible + third-party). |
| **`excess_readmission_ratio`** | `FLOAT` | `predicted_readmission_rate / expected_readmission_rate` | Risk-adjusted CMS penalty metric (`> 1.0000` triggers HRRP reimbursement penalty). |
| **`predicted_readmission_rate`** | `FLOAT` | CMS HRRP risk-standardized rate (`%`) | Hospital's 30-day readmission rate estimated from observed performance and patient mix. |
| **`expected_readmission_rate`** | `FLOAT` | CMS HRRP national benchmark rate (`%`) | Expected 30-day readmission rate for an average hospital treating the same patient case mix. |
| **`number_of_readmissions`** | `FLOAT` | `number_of_readmissions` (`readmissions_clean`) | Observed 30-day readmission episode count within the HRRP measurement window. |
| **`avoidable_readmissions_count`** | `INT` | `ROUND(((predicted - expected) / 100.0) * hrrp_discharges, 0)` | Estimated excess readmissions above CMS expectations (`0` when `ERR <= 1.0`; `NULL` if volume suppressed). |
| **`cost_outcome_index`** | `FLOAT` | `ROUND(avg_medicare_payment * excess_readmission_ratio, 2)` | Composite financial-clinical risk metric penalizing facilities with both high Medicare cost and high `ERR`. |

### Key Data Hygiene & Governance Rules

* **Leading-Zero Identifier Restoration:** Restored 6-digit string formatting (`zfill(6)`) on `rndrng_prvdr_ccn` and `facility_id` after `pandas` integer parsing stripped leading zeros (e.g., `010001`).
* **Privacy-Aware Null Retention:** Retained `3,683` valid `ERR` rows inside `readmissions_clean` where CMS intentionally suppressed `number_of_discharges` (`<25` cases) to avoid discarding measurable performance, while dropping `6,610` rows where `ERR` itself was suppressed.
* **Denominator Alignment for Avoidable Readmissions:** Calculated `avoidable_readmissions_count` exclusively against `hrrp_discharges` (the exact population from which `predicted` and `expected` rates were derived) rather than broader DRG discharge totals.

[Back to Table of Contents](#table-of-contents)

---

## 4. Executive Summary

Across **10,032 hospital-condition evaluations** (`2,705` hospitals), **48.45% (`4,861` records)** exceed the CMS `1.0000` Excess Readmission Ratio threshold, generating **11,964 estimated avoidable 30-day readmissions** at a national average Medicare payment of **\$12,010.63** (volume-weighted; `\$12,300` unweighted across evaluations). Diagnostic modeling separates high-volume systemic burden from isolated outlier severity: **Heart Failure (`4,834` avoidable readmissions)** and **Pneumonia (`4,421`)** drive **77.4% of all estimated avoidable readmissions** nationwide due to patient volume, whereas **Heart Attack (AMI)** carries the widest penalty exposure (**50.12%** of hospitals penalized) and **Hip & Knee Replacement** exhibits the most extreme single-facility outlier (**1.6297 ERR**). Meanwhile, evaluating cost against clinical quality reveals that higher Medicare reimbursement does not buy better readmission outcomes, accounting for less than 0.1% of the difference in hospital readmission performance nationwide, meaning higher spending fails to translate into fewer patient returns. Across all six tracked conditions, only **Hip & Knee Replacement** shows a consistent, measurable link between higher reimbursement and lower readmissions.

**Strategic Recommendation:** Clinical operations leadership should prioritize readmission reduction initiatives around **volume-weighted avoidable readmission counts** rather than single-metric `ERR` rankings, focusing first on multi-condition repeat offenders in **Florida, California, New York, Massachusetts, and New Jersey**, while auditing **High-Cost / Poor-Outcome** providers, particularly in **Hip & Knee Replacement**, where excess Medicare expenditure yields no measurable clinical return.

[Back to Table of Contents](#table-of-contents)

---

## 5. Exploratory Analysis & Diagnostic Findings

### 5.1 Condition-Level Readmission Burden (Severity vs. Penalty Breadth)

* **Question:** Which of the six CMS-tracked conditions carry the greatest readmission burden nationally, and what share of treating hospitals face HRRP penalties?
* **Key Findings:**
  * **High-Volume Drivers (`Heart Failure` & `Pneumonia`):** Measured across `2,542` and `2,526` hospitals respectively, Heart Failure (`4,834` avoidable readmissions) and Pneumonia (`4,421` avoidable readmissions) generate more than three-quarters of total national avoidable readmission volume despite modest national mean ERRs (`1.0015` and `1.0018`).
  * **Highest Penalty Breadth (`AMI`):** Over half of all evaluated hospitals treating **Heart Attack (AMI)** are actively penalized (**50.12%** above `1.0000` ERR), ahead of Heart Failure (**48.94%**) and COPD (**48.88%**).
  * **Worst Outlier Severity (`Hip & Knee Replacement`):** Carries the highest national mean ERR (**1.0037**) and the most extreme single-hospital outlier in the dataset (**1.6297 ERR**, nearly 63% above expected readmissions).
  * **Procedural Benchmark (`CABG`):** Coronary Artery Bypass Grafting ranks best on both national mean ERR (**0.9957**) and penalty exposure (**46.61%**) across `620` specialized surgical centers.

| Condition | Hospitals Measured | National Avg ERR | Worst Facility ERR | % Hospitals Penalized (`ERR > 1.0`) | Est. Avoidable Readmissions | Volume-Weighted Avg Medicare Payment |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **Hip & Knee Replacement** | 1,355 | `1.0037` | `1.6297` | 46.86% | 317 | \$14,261.02 |
| **COPD** | 2,140 | `1.0027` | `1.2545` | 48.88% | 963 | \$8,155.00 |
| **Heart Attack (AMI)** | 848 | `1.0021` | `1.2571` | **50.12%** | 1,102 | \$10,651.00 |
| **Pneumonia** | 2,526 | `1.0018` | `1.3638` | 48.42% | 4,421 | \$10,562.00 |
| **Heart Failure** | 2,542 | `1.0015` | `1.3606` | 48.94% | **4,834** | \$10,065.00 |
| **Coronary Artery Bypass (CABG)** | 620 | `0.9957` | `1.4237` | 46.61% | 327 | \$41,361.06 |

html
<p align="center">
  <img src="images/condition_readmission_burden.png" alt="Estimated Avoidable Readmissions and ERR Benchmark Deviation by Condition" width="850">
</p>


**Business Implication:** Penalty breadth and outlier severity represent distinct operational risks. Broad transitional-care protocols should prioritize **Heart Failure, Pneumonia, and AMI** where systemic exposure and patient volume are largest, while **Hip & Knee Replacement** warrants targeted surgical-pathway audits at severe outlier facilities.

---

### 5.2 Hospital-Level Outliers & Volume-Adjusted Patient Impact

- **Question:** Which individual hospitals rank worst on `ERR`, and how does that list change when ranked by absolute avoidable readmissions?
- **Key Findings:**
  - **Sort-Driven Ranking Shift (`Est. Avoidable Readmissions` vs. `ERR`):** Sorting the top table by **Est. Avoidable Readmissions** surfaces high-volume **Heart Failure** and **Pneumonia** facilities (`45-106` avoidable readmissions), whereas sorting the bottom table by **ERR** shifts the top rows entirely to **Hip & Knee Replacement (HKR)** programs (`1.510-1.583` ERR) with lower avoidable readmission counts (`2-8` cases).
  - **High-Volume Compounding (`Adventhealth Orlando, FL`):** Posts moderate ERRs (`1.145` in Heart Failure; `1.141` in Pneumonia) across massive cohorts (`3,487` and `3,588` HRRP discharges), compounding into **106 and 86 avoidable readmissions**, the #1 and #2 single-condition burdens in the nation (**239 total avoidable readmissions** across all evaluated conditions).
  - **High-Severity / Mid-Volume (`Maimonides Medical Center, NY`):** At less than a third of Adventhealth's Pneumonia volume (`975` discharges), its severe **1.3011 ERR** (`23.7%` predicted vs. `18.2%` expected) generates **53 avoidable readmissions**.
  - **Recurring Dual-Condition Outlier (`Oroville Hospital, CA`):** Holds the worst national ERR for both **Heart Failure (`1.3606`, `+6.94%` rate deviation)** and **COPD (`1.2545`, `+5.29%` rate deviation)**.
  - **Low-Volume Extreme Outlier (`Fairfield Medical Center, OH`):** Records the dataset's highest single ERR (**1.6297** in Hip & Knee Replacement), but across only `23` discharges, representing a localized clinical anomaly rather than mass patient volume.

 <p align="center">
  <img src="images/top_hospitals_ar_err.png" alt="Top Hospitals by Estimated Avoidable Readmissions and Rate Deviation" width="850">
</p>


**Business Implication:** Ranking hospitals solely by raw `ERR` surfaces low-volume statistical extremes like Fairfield Medical Center (`23` cases) or high-ERR surgical outliers such as Carle Bromenn Medical Center (`1.583` ERR, `8` avoidable readmissions). Prioritizing interventions by **avoidable readmission count** directs care-transition funding to high-volume hubs like **Adventhealth Orlando, Maimonides Medical Center, South Shore Hospital (MA), and West Jersey Hospital (NJ)** where modest rate reductions prevent hundreds of repeat hospitalizations.

---

### 5.3 Geographic & Multi-Condition Systemic Clustering

* **Question:** Which states carry the greatest readmission burden, and which hospitals fail across multiple conditions simultaneously?
* **Key Findings:**
  * **Northeast Systemic Elevation (`MA` & `NJ`):** **Massachusetts (`1.0350` avg ERR)** and **New Jersey (`1.0258` avg ERR)** record the highest state-level readmission ratios nationally, with **~64% of evaluated hospital-condition lines actively penalized**, contrasting sharply with **Utah and Idaho (`~0.94` avg ERR; `~17%` penalized)**.
  * **High-Cost Financial Amplification (`California`):** Combines an elevated state ERR (`1.0103`, `55.23%` of `880` lines penalized) with the highest baseline Medicare reimbursement (**\$16,153.36** avg payment), driving the nation's highest state **Cost-Outcome Index (\$16,255.79)** and **1,206 avoidable readmissions** (second only to **Florida's 1,409**).
  * **Hospital-Wide Repeat Offenders:** **Adventhealth Orlando (FL)** is penalized across **all 6 tracked conditions** (`3,837` discharges, `1.1426` avg ERR), while **Winchester Hospital (MA)** and **St. Lucie Medical Center (FL)** fail on **5 of 5 evaluated conditions** with per-patient severity reaching `1.22` and `1.20` ERR.

<p align="center">
  <img src="images/geographic_readmission_burden.png" alt="U.S. State-Level Avoidable Readmissions and Condition ERR Heatmap" width="900">
</p>

![Geographic_readmission_burden](images/geographic_readmission_burden.png)

**Business Implication:** Heavy clustering of multi-condition repeat offenders in **Massachusetts and Florida**, along with high absolute avoidable counts in **FL, CA, NY, MA, and NJ**, indicates regional post-acute discharge and primary-care handoff gaps. Hospital-wide transitional care redesign in these five states offers substantially higher ROI than fragmented single-condition fixes.

---

### 5.4 Cost vs. Outcome Efficiency Matrix (Does Spending Buy Better Outcomes?)

* **Question:** Does higher average Medicare payment per discharge translate into lower 30-day excess readmission rates?
* **Key Findings:**
  * **National Statistical Independence ($r = -0.0313$):** Across all `10,032` hospital-condition pairs, Medicare reimbursement explains **less than 0.1% of ERR variance** ($r = -0.0313$, $p = 0.0017$; Spearman $\rho = -0.0124$, $p = 0.21$), confirming that higher spending does not reliably buy lower readmission rates.
  * **Condition Quadrant Separation:**
    * **High Cost - Good Outcome (`CABG`):** At **\$41,361.06** volume-weighted payment (`3.4×` the \$12,010.63 national benchmark), CABG achieves the lowest ERR (`0.9957`), driven by standardized surgical protocols rather than spending alone.
    * **High Cost - Poor Outcome (`Hip & Knee Replacement`):** The only condition above national baselines on both cost (**\$14,261.02**) and readmissions (**1.0037 ERR**), and the **only condition showing a meaningful negative cost-ERR correlation** ($r = -0.1296$, $p < 0.0001$), where higher-reimbursed providers achieve measurably lower readmissions.
    * **Commodity Core (`Heart Failure`, `Pneumonia`, `AMI`, `COPD`):** All four cluster tightly around `1.0015-1.0027` ERR despite payments ranging from `\$8,155` (COPD) to `\$10,651` (AMI).
  * **Extreme Cost-Outcome Outliers:** Safety-net and urban teaching centers such as **Harris Health (TX; \$121,092 Heart Failure payment, `1.033` ERR, `10.2` RCOI)** and **John H. Stroger Jr. Hospital (IL; \$53.9K-\$65.5K across 4 conditions)** exhibit extreme Cost-Outcome Index scores driven by complex, high-acuity urban patient populations.

<p align="center">
  <img src="images/cost_vs_outcome_matrix.png" alt="Avg Medicare Payment vs. Excess Readmission Ratio Scatter and Cost-Outcome Index Distribution" width="850">
</p>


**Business Implication:** Because excess Medicare spending fails to reduce readmissions across 5 of the 6 tracked conditions, hospital leadership should pivot from increasing inpatient expenditure to **auditing clinical discharge workflows and post-acute follow-up protocols**. Conversely, **Hip & Knee Replacement** warrants targeted benchmarking of high-performing surgical bundles to understand why higher-reimbursed programs achieve lower readmission rates.

[Back to Table of Contents](#table-of-contents)

---

## 6. Recommendations & Business Implications

| Priority | Observed Pattern in Data | Recommended Action | Expected Business Outcome | Success Metrics |
| :--- | :--- | :--- | :--- | :--- |
| **Critical** | **Heart Failure (`4,834`)** and **Pneumonia (`4,421`)** drive **77.4%** of national avoidable readmissions, concentrated in high-volume hubs (`Adventhealth Orlando`, `Maimonides`, `South Shore`). | Deploy structured **72-hour post-discharge nurse follow-up and medication reconciliation** for HF and Pneumonia discharges at top-50 volume hospitals. | Reduce high-volume avoidable readmissions and reverse CMS HRRP reimbursement penalties. | 30-day condition ERR, avoidable readmission count, CMS penalty % reduction. |
| **High** | **48.45% (`4,861`)** of hospital-condition lines are penalized, with multi-condition repeat offenders clustered in **MA (`64%` penalized)** and **FL (`1,409` avoidable cases)**. | Implement **hospital-wide transitional care bundles** (standardized discharge checklists + PCP handoffs) across facilities failing `>= 4` HRRP conditions. | Eliminate systemic cross-departmental discharge failures rather than treating single conditions in isolation. | Number of penalized conditions per hospital, state average ERR (`MA`, `NJ`, `FL`). |
| **High** | **Hip & Knee Replacement** is the sole **High-Cost / Poor-Outcome** condition (`1.0037` ERR, `1.6297` max) and the only condition with a cost-outcome slope ($r = -0.1296$). | Audit care pathways separating top-quartile vs. bottom-quartile Hip & Knee programs (e.g., pre-hab, physical therapy, home-health bundles). | Improve orthopedic surgical recovery consistency and eliminate extreme `> 1.30` ERR outliers. | Hip & Knee ERR distribution, Cost-Outcome Index (`< 1.10` target). |
| **Medium** | High-cost urban centers (`Harris Health`, `Stroger Hospital`) post extreme **Cost-Outcome Index** scores (`4.0-10.2` RCOI) due to high baseline payments. | Pair **Cost-Outcome Index** screening with safety-net / teaching-hospital peer grouping before triggering financial audits. | Distinguish true billing/process inefficiency from high-acuity disproportionate-share hospital (DSH) case complexity. | Peer-adjusted RCOI, excess payment per non-penalized discharge. |

[Back to Table of Contents](#table-of-contents)

---

## 7. Limitations & Further Investigation

1. **Cross-Sectional Administrative Aggregation:** CMS HRRP and inpatient payment files report facility-level averages over a multi-year performance window (`July 2021 - June 2024`) without patient-level timestamps, preventing longitudinal survival modeling or individual patient comorbidity tracking.
2. **CMS Low-Volume Suppression (`<25` Cases):** `3,683` rows in `readmissions_clean` (and corresponding joins in `combined_master`) carry valid `ERR` values but suppressed `hrrp_discharges` (`discharge_data_status = 'Suppressed'`), meaning national avoidable readmission totals (`11,964`) represent a conservative lower bound across reportable-volume cohorts.
3. **Lack of Structural Hospital Covariates:** Public payment files do not explicitly flag teaching status, Disproportionate Share Hospital (DSH) safety-net status, or regional wage-index adjustments, factors that elevate baseline Medicare payments at urban safety-net centers (`Harris Health`, `John H. Stroger Jr. Hospital`) independently of clinical efficiency.

### Areas for Further Investigation

| Investigation Area | Additional Data Required | Analytical Objective |
| :--- | :--- | :--- |
| **Safety-Net & Wage-Index Adjustment** | CMS Impact File (DSH index, teaching status, geographic wage index) | Normalize `avg_medicare_payment` so cost-outcome comparisons control for regional labor costs and indigent-care supplements. |
| **Post-Acute Care Transition Linkage** | Skilled Nursing Facility (SNF) & Home Health utilization rates by CCN | Test whether regional readmission gaps (`MA`/`NJ` vs. `UT`/`ID`) correlate with post-acute discharge destinations. |
| **Multi-Year HRRP Penalty Trajectory** | Historical CMS HRRP files (`FY 2021 - FY 2026`) | Track whether repeat offenders improve after initial CMS payment penalties or remain structurally penalized year-over-year. |

[Back to Table of Contents](#table-of-contents)

---

## 8. Project Files & Deliverables

| Deliverable | Description |
| :--- | :--- |
| [Data Acquisition & Quality Audit Notebook](note/CareMetrics_Analytics_Initiative_Project.ipynb) | Python (`pandas`, `numpy`) ingestion of `145,879` inpatient DRG rows and `18,330` HRRP rows, 6-digit CCN zero-padding, and CMS privacy-suppression audit |
| [Analytical SQL Pipeline](note/CareMetrics_SQL.sql) | T-SQL DRG-to-condition grain resolution (`combined_master`), national condition profiling, hospital rankings, repeat-offender detection, and Cost-Outcome matrix |
| [Power BI Executive Dashboard](note/hrrp_dashboard.pdf) | 3-page interactive Power BI report covering **Executive Overview**, **Readmission Burden Analysis**, and **Cost & Outcome Analysis** |
| [Data Dictionary](data/caremetrics_data_dictionary.md) | Complete table lineage, grain specifications, and column-by-column definitions for `costs_clean`, `readmissions_clean`, and `combined_master` |
| [Processed Analytical Datasets](data/combined_master_latest.csv) | Cleaned source extracts (`costs_clean.csv`, `readmissions_clean.csv`) and final joined analytical table (`combined_master_latest.csv`) |

**Primary tools:** Python (`pandas`, `numpy`), Microsoft SQL Server (T-SQL), Power BI

**Author:** Mishael Alelume | CareMetrics Analytics Initiative

[Back to Table of Contents](#table-of-contents)
