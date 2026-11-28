-- ============================================================
-- CareMetrics Analytics Initiative
-- Hospital Readmission & Cost Efficiency Analysis
-- ============================================================

CREATE DATABASE CareMetrics;

USE CareMetrics;

-- Preview the query

SELECT * FROM costs_clean
SELECT * FROM readmissions_clean


-- ============================================================
-- GRAIN MISMATCH — DESIGN DECISION
-- ============================================================
-- ISSUE: costs_clean is grained at hospital + DRG code (procedure type).
-- readmissions_clean is grained at hospital + condition (HRRP measure).
-- A single condition (e.g. Heart Failure) maps to multiple DRG codes,
-- since CMS assigns separate DRGs by severity/complication level, but
-- HRRP reports one ERR per hospital per condition regardless of severity.
--
-- IMPACT IF UNRESOLVED: a direct join on facility ID multiplies every
-- readmission row across all matching DRG rows for that hospital,
-- inflating the joined table to 360,936 rows and invalidating any
-- hospital-condition aggregate calculated from it.
--
-- RESOLUTION: classify each DRG into its parent HRRP condition, aggregate
-- costs to hospital + condition grain, then join to readmissions at that
-- matching grain.
-- ============================================================


DROP TABLE IF EXISTS combined_master;

-- First, classify each DRG into its HRRP condition
WITH drg_class AS (
    SELECT *,
        CASE 
            WHEN drg_cd IN (291, 292, 293) THEN 'Heart Failure'
            WHEN drg_cd IN (177, 178, 179, 193, 194, 195) THEN 'Pneumonia'
            WHEN drg_cd IN (190, 191, 192) THEN 'COPD'
            WHEN drg_cd IN (280, 281, 282) THEN 'Heart Attack (AMI)'
            WHEN drg_cd IN (231, 232, 233, 234, 235, 236) THEN 'Coronary Artery Bypass (CABG)'
            WHEN drg_cd IN (469, 470) THEN 'Hip & Knee Replacement'
            ELSE 'Other'
        END AS condition
    FROM costs_clean
),

-- Then aggregate ONLY within each condition per hospital
costs_by_condition AS (
    SELECT
        rndrng_prvdr_ccn AS provider_ccn,
        rndrng_prvdr_org_name AS provider_name,
        rndrng_prvdr_state_abrvtn AS state,
        rndrng_prvdr_city AS city,
        condition,
        ROUND(SUM(avg_mdcr_pymt_amt * tot_dschrgs) / NULLIF(SUM(tot_dschrgs), 0), 2) AS avg_medicare_payment,
        ROUND(SUM(avg_tot_pymt_amt * tot_dschrgs) / NULLIF(SUM(tot_dschrgs), 0), 2) AS avg_total_payment,
        
        SUM(tot_dschrgs) AS condition_discharges
    FROM drg_class
-- query only HRRP-relevant DRGs
    WHERE condition <> 'Other'  
    GROUP BY
        rndrng_prvdr_ccn,
        rndrng_prvdr_org_name,
        rndrng_prvdr_state_abrvtn,
        rndrng_prvdr_city,
        condition
)

-- Now join at the correct granularity: hospital + condition
SELECT
    c.provider_ccn,
    c.provider_name,
    c.state,
    c.city,
    c.condition,
    c.condition_discharges,
    c.avg_medicare_payment,
    c.avg_total_payment,
    r.excess_readmission_ratio,
    r.predicted_readmission_rate,
	r.number_of_readmissions,
    r.expected_readmission_rate,
    r.number_of_discharges AS hrrp_discharges,
    ROUND(c.avg_medicare_payment * r.excess_readmission_ratio, 2) AS cost_outcome_index
INTO combined_master
FROM costs_by_condition c
INNER JOIN readmissions_clean r
    ON c.provider_ccn = r.facility_id
    AND c.condition = CASE r.measure_name
        WHEN 'READM-30-HF-HRRP' THEN 'Heart Failure'
        WHEN 'READM-30-HIP-KNEE-HRRP' THEN 'Hip & Knee Replacement'
        WHEN 'READM-30-PN-HRRP' THEN 'Pneumonia'
        WHEN 'READM-30-COPD-HRRP' THEN 'COPD'
        WHEN 'READM-30-AMI-HRRP' THEN 'Heart Attack (AMI)'
        WHEN 'READM-30-CABG-HRRP' THEN 'Coronary Artery Bypass (CABG)'
    END;


-- Verify the joined table
SELECT
    COUNT(*) AS total_rows,
    COUNT(DISTINCT provider_ccn) AS unique_providers,
    COUNT(DISTINCT condition) AS conditions_covered,
    COUNT(DISTINCT state) AS states_covered
FROM combined_master;

-- view table
SELECT * FROM combined_master


-- ANALYTICS QUERIES 
-- ============================================================
-- The first part of this query addresses the QUESTION: Why are certain patient groups being readmitted within 30 days of discharge
-- and which conditions, hospitals, and regions carry the greatest readmission burden nationally?
-- ============================================================

-- 1. Which conditions carry the greatest readmission burden nationally
-- and what proportion of hospitals treating those patients are actively being penalised by CMS for it

SELECT condition,
    COUNT(DISTINCT provider_ccn) AS hospitals_measured,
    ROUND(AVG(excess_readmission_ratio), 4) AS avg_err,
    ROUND(MIN(excess_readmission_ratio), 4) AS best_err,
    ROUND(MAX(excess_readmission_ratio), 4) AS worst_err,
-- Proportion of hospitals ABOVE the CMS penalty threshold
    ROUND( 100.0 * SUM(CASE WHEN excess_readmission_ratio > 1.0 THEN 1 ELSE 0 END)/ COUNT(*), 2 ) AS pct_above_penalty_threshold
FROM combined_master
GROUP BY condition
ORDER BY avg_err DESC;


-- ==================================================================================
-- ------------------------------------------------------------
-- FINDING: Hip & Knee Replacement carries the highest average ERR
-- (1.0037) and the most extreme individual outlier in the dataset
-- (1.6297) — nearly 63% above CMS-expected readmissions at a single
-- facility. AMI shows the highest penalty exposure of any condition:
-- over 1 in 2 treating hospitals (50.12%) are penalized, followed by
-- Heart Failure (48.94%) and COPD (48.88%), despite all three holding
-- modest national average ERRs (1.0015–1.0027). Heart Failure and
-- Pneumonia carry the largest measured hospital populations (2,542
-- and 2,526 respectively). CABG ranks most favorably on both average
-- ERR (0.9957) and penalty exposure (46.61%) across its smaller,
-- more concentrated network of 620 facilities.
--
-- IMPLICATION: Penalty exposure and average ERR magnitude are
-- distinct risk signals. A condition with a near-baseline average ERR
-- (AMI, HF, COPD) can still represent the largest systemic penalty
-- risk if failure is widespread rather than isolated. Readmission
-- reduction efforts should prioritize AMI, Heart Failure, and COPD by
-- breadth of exposure, and Hip & Knee Replacement by severity of
-- worst-case outliers.
-- ------------------------------------------------------------
-- ==================================================================================


-- ============================================================
-- 2. Which hospitals are the TOP 5 worst performers and how do they rank against their peers treating the same patients

WITH rankedhospitals AS (
	SELECT provider_ccn,
		provider_name,
		state,
		condition,
		condition_discharges,
		excess_readmission_ratio,
		predicted_readmission_rate,
		expected_readmission_rate,
	-- Rank hospitals within each condition by ERR
		DENSE_RANK() OVER ( PARTITION BY condition ORDER BY excess_readmission_ratio DESC ) AS readmission_rank
	FROM combined_master
	WHERE excess_readmission_ratio > 1.0

	)
SELECT condition,
    provider_name,
    state,
    excess_readmission_ratio AS worst_err,
	(predicted_readmission_rate - expected_readmission_rate) AS rate_deviation,
    condition_discharges
FROM rankedhospitals
WHERE readmission_rank <= 5
ORDER BY condition

-- ==================================================================================
-- This resulting table presents the five hospitals with the highest Excess Readmission Ratio 
-- within each condition, alongside their rate deviation and condition-specific discharge volume.
-- ==================================================================================

-- ------------------------------------------------------------
-- FINDING: Oroville Hospital (CA) is a recurring critical outlier,
-- holding the worst ERR for both COPD (1.2545) and Heart Failure
-- (1.3606) — rate deviations of 5.29% and 6.94% respectively, meaning
-- 5–7 additional patients per 100 return beyond CMS expectation across
-- both cohorts. Robert Wood Johnson University Hospital (NJ) leads
-- CABG at 1.4237 ERR with a 4.87% rate deviation across a substantial
-- 180-discharge cohort. Fairfield Medical Center (OH) holds the single
-- highest ERR in the dataset (1.6297) for Hip & Knee Replacement, though
-- at a low volume of 23 discharges — indicating a concentrated clinical
-- risk rather than a systemic one.
--
-- IMPLICATION: Worst-case ERR alone does not indicate scale of harm.
-- Fairfield's outlier is severe but low-volume; Oroville's dual-condition
-- failure and Robert Wood Johnson's high-volume CABG failure represent
-- larger absolute patient exposure and should be prioritized for
-- intervention ahead of single-metric severity rankings.
-- ------------------------------------------------------------




-- =================================================================================
-- 3: Which hospitals generate the highest absolute volume of avoidable readmissions nationally?
-- ============================================================
-- NOTE ON METHOD: ERR alone does not distinguish real-world impact.
-- A hospital with an ERR of 1.60 treating 200 patients annually has a
-- smaller absolute footprint than one with an ERR of 1.14 treating
-- 5,000. Avoidable readmissions are calculated against condition-specific
-- discharge volume (from readmissions_clean) rather than hospital-wide
-- discharge totals, so the rate deviation is applied only to the
-- population it was derived from.
-- ============================================================
-- ============================================================

SELECT TOP 10
    condition,
    provider_name,
    state,
    hrrp_discharges                             AS condition_discharges,
    ROUND(excess_readmission_ratio, 4)          AS excess_readmission_ratio,
    ROUND(predicted_readmission_rate, 2)        AS predicted_readmission_rate,
    ROUND(expected_readmission_rate, 2)         AS expected_readmission_rate,
-- Avoidable readmissions calculated against condition-specific discharge volume for mathematical accuracy
    ROUND(((predicted_readmission_rate - expected_readmission_rate) / 100.0) * hrrp_discharges, 0 ) AS avoidable_readmissions_count
FROM combined_master
WHERE excess_readmission_ratio > 1.0
  AND hrrp_discharges IS NOT NULL
ORDER BY avoidable_readmissions_count DESC;

-- ==================================================================================

-- This resulting table surfaces the top ten highest-volume avoidable readmission tracks nationwide

-- ------------------------------------------------------------
-- FINDING: Adventhealth Orlando (FL) dominates absolute national risk,
-- holding the #1 and #2 spots (Heart Failure and Pneumonia). Its high
-- discharge volume (3,400+ per condition) combined with a moderate 1.14
-- ERR compounds into 106 and 86 avoidable readmissions — the largest
-- absolute burden in the dataset. Maimonides Medical Center (NY) shows
-- a different failure pattern: at a third of Adventhealth's volume
-- (975), its severe 1.3011 ERR still yields 53 avoidable readmissions,
-- demonstrating that high-severity, lower-volume outliers can match
-- large facilities in absolute impact. South Shore (MA), West Jersey
-- (NJ), and Mary Washington (VA) round out the top 10, each with
-- avoidable counts between 45–52.
--
-- IMPLICATION: Moderate ERRs (1.14–1.23) at high baseline volume
-- (1,000+ discharges) systematically generate the highest absolute
-- concentration of unnecessary readmissions nationally. Intervention
-- prioritization by absolute count, not ERR alone, surfaces a
-- different — and arguably more actionable — set of target hospitals
-- than a pure ERR ranking would.
-- ------------------------------------------------------------

-- ==================================================================================


-- ============================================================
-- 4: Which states carry the highest readmission burden, highlighting what percentage faces penalties

SELECT state,
    COUNT(DISTINCT provider_ccn) AS unique_hospitals,
    COUNT(*) AS total_conditions_measured,
    ROUND(
        100.0 * SUM(CASE WHEN excess_readmission_ratio > 1.0 THEN 1 ELSE 0 END) 
        / COUNT(*), 2
    ) AS pct_conditions_penalized,
    
    ROUND(AVG(excess_readmission_ratio), 4) AS avg_state_err,
    ROUND(AVG(avg_medicare_payment), 2) AS avg_medicare_payment,
    ROUND(AVG(cost_outcome_index), 2) AS avg_cost_outcome_index
FROM combined_master
GROUP BY state
ORDER BY avg_state_err DESC;


-- ==================================================================================

-- This resulting table aggregates hospital performance to the state level, uncovering a profound geographic divide in healthcare quality 
-- and revealing how regional readmission penalties interact with underlying Medicare cost structures.

-- ------------------------------------------------------------
-- FINDING: Massachusetts (1.0350) and New Jersey (1.0258) post the
-- highest average state-level ERRs nationally, with ~64% of measured
-- hospital-condition lines actively penalized in both states — pointing
-- to systemic, not isolated, transitional care failures in the
-- Northeast. California shows a distinct pattern: a more moderate
-- average ERR (1.0103) combined with the highest baseline cost
-- structure in the dataset ($16,153.36 avg payment) drives its
-- cost-outcome index to $16,255.79 — the highest of any state — while
-- 55.23% of its 880 measured hospital-condition lines are penalized.
-- By contrast, Utah and Idaho maintain the lowest average ERRs in the
-- dataset (~0.94) with penalty exposure near 17%.
--
-- IMPLICATION: Readmission risk is not evenly distributed geographically.
-- High-cost states like California compound the same relative outcome
-- failure into far larger absolute financial exposure than low-cost
-- states like Alabama ($9,563.92 avg payment). State-level policy or
-- care-coordination interventions likely have higher marginal value in
-- MA, NJ, and CA than in already-optimized regions like UT and ID.
-- ------------------------------------------------------------
-- ============================================================


-- ==================================================================================
-- 5: Which hospitals are repeat offenders, penalized across multiple distinct HRRP conditions simultaneously?


SELECT 
    provider_ccn,
    MAX(provider_name) AS provider_name,
    MAX(state) AS state,
    COUNT(*) AS total_conditions_evaluated,
    
-- Count how many distinct conditions are actively triggering a CMS penalty
    SUM(CASE WHEN excess_readmission_ratio > 1.0 THEN 1 ELSE 0 END) AS penalized_condition_count,

-- Calculate the proportion of a hospital's evaluated lines that are failing
    ROUND( 100.0 * SUM(CASE WHEN excess_readmission_ratio > 1.0 THEN 1 ELSE 0 END) / COUNT(*), 2 ) AS pct_lines_penalized,
    ROUND(AVG(excess_readmission_ratio), 4) AS avg_hospital_err,
    SUM(condition_discharges) AS total_hospital_discharges
FROM combined_master
GROUP BY provider_ccn
-- Filter for high-risk repeat offenders failing across 4 or more distinct clinical conditions
HAVING SUM(CASE WHEN excess_readmission_ratio > 1.0 THEN 1 ELSE 0 END) >= 4
ORDER BY penalized_condition_count DESC, avg_hospital_err DESC;

-- ==================================================================================

-- This query filters for the real "repeat offenders"—hospitals triggering penalties across 4, 5, or all 6 tracked conditions. 
-- ------------------------------------------------------------
-- FINDING: Adventhealth Orlando is penalized across all 6 tracked
-- conditions — combined with its high discharge volume (3,837), its
-- 1.1426 average ERR represents the largest sustained financial and
-- clinical exposure of any single hospital. Smaller facilities —
-- Winchester Hospital (MA) and St Lucie Medical Center (FL) — are
-- penalized on 5 of 5 evaluated conditions, with per-patient severity
-- (ERR up to 1.22 and 1.20) exceeding Adventhealth's. Massachusetts
-- and Florida hospitals are disproportionately represented at the top
-- of this list.
--
-- IMPLICATION: Multi-condition penalty exposure is concentrated in a
-- small number of hospitals rather than spread evenly — and the
-- geographic clustering in MA and FL suggests regional discharge and
-- transitional-care practices, not isolated facility-level failures,
-- are a contributing factor. These repeat offenders are the highest-
-- value targets for a hospital-level (rather than condition-level)
-- intervention program.
-- ------------------------------------------------------------

-- ==================================================================================


-- The Second part of this analysis addresses the QUESTION: Cost vs outcome

-- ==================================================================================
-- 5. HOSPITAL LAYER COST VS OUTCOME MATRIX PER CONDITION PEER GROUP
-- Does higher Medicare payment correlate with lower readmission rates — i.e. does spending buy better outcomes?
-- ==================================================================================

WITH condition_benchmarks AS (
    SELECT
        condition,
        -- Calculate the volume-weighted baseline standard for each specific condition
        ROUND(SUM(avg_medicare_payment * condition_discharges) / SUM(condition_discharges), 2) AS nat_avg_payment,
        ROUND(AVG(excess_readmission_ratio), 4) AS nat_avg_err
    FROM combined_master
    GROUP BY condition
)
SELECT
	c.condition,
    c.provider_name,
    c.state,
    ROUND(c.avg_medicare_payment, 2) AS avg_cost,
    ROUND(c.excess_readmission_ratio, 4) AS avg_err,
    b.nat_avg_payment,
    b.nat_avg_err,
    
    -- Quadrant logic: Evaluates each hospital against its exact condition's national baseline
    CASE
        WHEN c.avg_medicare_payment > b.nat_avg_payment AND c.excess_readmission_ratio > b.nat_avg_err 
        THEN 'High Cost — Poor Outcome'
        
        WHEN c.avg_medicare_payment > b.nat_avg_payment AND c.excess_readmission_ratio <= b.nat_avg_err 
        THEN 'High Cost — Good Outcome'
        
        WHEN c.avg_medicare_payment <= b.nat_avg_payment AND c.excess_readmission_ratio > b.nat_avg_err 
        THEN 'Low Cost — Poor Outcome'
        
        ELSE 'Low Cost — Good Outcome'
    END AS cost_outcome_category
FROM combined_master c
INNER JOIN condition_benchmarks b 
    ON c.condition = b.condition
ORDER BY c.condition, cost_outcome_category, avg_cost DESC;


-- ==================================================================================
-- ------------------------------------------------------------
-- FINDING (condition-level, n=6): National benchmarks are avg payment
-- $12,010.63 and avg ERR 1.0018. CABG is the standout: nearly 3.5x
-- more expensive than any other tracked condition ($41,361.06) yet
-- posts the best ERR in the dataset (0.9957) — High Cost, Good Outcome.
-- Hip & Knee Replacement is the only condition classified High Cost,
-- Poor Outcome ($14,261.02 / 1.0037). The remaining four conditions
-- (Pneumonia, Heart Failure, AMI, COPD) all fall within 0.001 of the
-- national avg ERR regardless of cost, showing no meaningful
-- cost-outcome separation among the most common conditions.
--
-- FINDING (hospital-level, n=10,032 hospital-condition pairs): A
-- 6-category condition comparison cannot establish a true relationship,
-- so a Pearson correlation was run across every hospital-condition
-- pair. Result: r = -0.0313 (p = 0.0017) — statistically significant
-- due to sample size, but practically negligible; cost explains under
-- 0.1% of ERR variance nationally. Spearman's rho (-0.0124, p = 0.21)
-- confirms no monotonic relationship either. The single exception is
-- Hip & Knee Replacement, where the correlation strengthens to
-- r = -0.1296 (p < 0.0001) — the only condition where higher payment
-- is meaningfully, if modestly, associated with lower excess
-- readmissions.
--
-- IMPLICATION: Medicare payment amount is not a reliable predictor of
-- readmission performance at the national level. Hospitals cannot be
-- assumed to "buy" better outcomes through higher-cost care delivery.
-- CABG's favorable position is more plausibly explained by its
-- procedural standardization and lower comorbidity variance than by
-- spending itself. This directly answers the business question:
-- excess Medicare expenditure, on average, does not translate into
-- measurably better readmission outcomes — reframing the operational
-- question from "are we spending enough" to "are we spending on the
-- right processes." Hip & Knee Replacement is the one condition
-- warranting targeted investigation into what higher-cost providers
-- are doing differently.
-- ------------------------------------------------------------
-- ==================================================================================

-- Add Avoidable Readmissions to the final table before export
ALTER TABLE combined_master
ADD avoidable_readmissions_count INT;


UPDATE combined_master
SET avoidable_readmissions_count =
CASE
    WHEN hrrp_discharges IS NULL OR excess_readmission_ratio IS NULL 
    THEN NULL
    WHEN excess_readmission_ratio > 1.0 
    THEN ROUND(
        ((predicted_readmission_rate - expected_readmission_rate) / 100.0) * hrrp_discharges, 0 )
    ELSE 0
END;

-- lets create another column to buttress the hrrp discharge column

ALTER TABLE combined_master
ADD discharge_data_status VARCHAR(20);

UPDATE combined_master
SET discharge_data_status =
    CASE
        WHEN hrrp_discharges IS NULL THEN 'Suppressed'
        ELSE 'Available'
    END;


-- creating a new composite key (unique identifier)
ALTER TABLE combined_master
ADD provider_condition_key VARCHAR(100);

UPDATE combined_master
SET provider_condition_key = provider_ccn + '_' + condition;


-- Export tables to Power BI for visualization
SELECT * FROM combined_master




