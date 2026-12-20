# Estonian Legal Framework for SaaS

## Key Legislation

### Data Protection
- **GDPR ([CELEX:32016R0679](https://eur-lex.europa.eu/legal-content/EN/TXT/HTML/?uri=CELEX:32016R0679))** & **Isikuandmete kaitse seadus (IKS)** — Personal Data Protection Act (sources verified 2026-12-20)
  - IKS implements GDPR in Estonian national law, defines AKI powers, and sets children's digital consent age at 13
  - Conditional GDPR compliance duties (no general AKI processing registration):
    - **Records of processing activities (Art. 30)**: required unless the Art. 30(5) SME (<250 employees) exemption applies (does not apply to non-occasional processing, risky processing, or Art. 9/10 data)
    - **DPIA (Art. 35)**: required when processing is likely to result in a high risk (e.g., large-scale special categories under Art. 35(3)(b)); prior AKI consultation (Art. 36) only if high risk remains unmitigated
    - **DPO notification to AKI (Art. 37(7))**: publish and communicate DPO contact details to AKI only when a DPO is required (Art. 37(1)) or designated

### E-Commerce
- **Infoühiskonna teenuse seadus (InfoTS)** — Information Society Services Act
  - Implements E-Commerce Directive in Estonia
  - Requirements for SaaS: provider identification, pricing transparency, order confirmation
  - Service provider must display: name, registry code, address, email, VAT number

### Consumer Protection
- **Võlaõigusseadus (VÕS)** — Law of Obligations Act ([Riigi Teataja, redaction in force 14.12.2026–31.12.2026](https://www.riigiteataja.ee/akt/104122026017), [TTJA consumer contracts](https://ttja.ee/eraklient/tarbijaoiguste-valdkond/tarbija-oigused-ja-kohustused/tarbijalepingud); verified 2026-12-20)
  - 14-day consumer distance-contract withdrawal right under **VÕS §§ 53, 56**, subject to statutory exceptions — distinguish paid services under **VÕS § 53(4)(1)** (withdrawal right ends only after **full performance** begun with the consumer's prior express consent and acknowledgement of losing the withdrawal right upon full performance) from paid digital content not supplied on a tangible medium under **VÕS § 53(4)(7¹)** (requires all three: delivery begun before expiry of the withdrawal period with the consumer's prior express consent, the consumer's acknowledgement of losing the withdrawal right, and the trader's confirmation on a durable medium under **VÕS § 55(1)–(2)** confirming the contract and that the consumer gave that prior express consent and acknowledgement)
- **Tarbijakaitseseadus (TKS)** — Consumer Protection Act
  - Clear pricing and contract/renewal disclosure
  - Unfair commercial practices prohibition
  - Complaint handling procedure and TTJA supervision

### Commercial Code
- **Äriseadustik (ÄS)** — Commercial Code
  - OÜ (Osaühing) formation and management
  - Board member duties and liability
  - Annual reporting requirements
  - Minimum share capital: 0.01 EUR (since 2023)

### Accounting
- **Raamatupidamise seadus (RPS)** — Accounting Act
  - Bookkeeping in EUR
  - Annual report filing to Äriregister
  - Digital record retention: 7 years

## OÜ Legal Obligations

### Board Member Duties
- Duty of care and loyalty
- Personal liability for damages caused by breach of duty
- Must act in the company's best interests
- Cannot compete with the company without shareholder approval
- Annual report submission deadline: 6 months after financial year end

### Tax Obligations (EMTA)
- **Corporate tax (from 1 January 2025):** 0% on retained earnings, 22/78 on distributions ([tax rates](https://www.emta.ee/en/business-client/taxes-and-payment/income-and-social-taxes/tax-rates)) — the lower 14/86 regular-distribution rate was abolished from 2025
- **VAT (from 1 July 2025):** 24% standard rate ([VAT](https://www.emta.ee/en/business-client/taxes-and-payment/value-added-tax)); registration threshold 40,000 EUR/year, unrelated to the rate change date ([registration](https://www.emta.ee/en/business-client/taxes-and-payment/value-added-tax/registration-vat-payer/obligation-register-taxable-person))
- **Employment:** social tax 33% (unchanged 2024-2026), withheld income tax 22% (from 1 January 2025), unemployment insurance 1.6% employee + 0.8% employer (from 1 January 2025 to end of 2028) ([rates](https://www.emta.ee/en/business-client/taxes-and-payment/income-and-social-taxes/tax-rates), [unemployment insurance premiums](https://www.emta.ee/en/business-client/taxes-and-payment/income-and-social-taxes/unemployment-insurance-premiums))
- **Monthly declarations:** TSD (employment taxes, due the month after payment) by the 10th ([TSD](https://www.emta.ee/en/business-client/taxes-and-payment/income-and-social-taxes/submission-declaration-form-tsd)), KMD (VAT) by the 20th of the following month ([KMD](https://www.emta.ee/en/business-client/taxes-and-payment/value-added-tax/filing-vat-returns-and-reports))
- Rates and deadlines change by year and by transaction date — verify against EMTA for the period under analysis before relying on any figure above

### e-Residency Specifics
- Digital ID for company management (not physical residency)
- Can sign documents, file taxes, manage banking remotely
- Cannot use for personal tax residency in Estonia
- Company must still comply with all Estonian obligations
- Recommended: hire an Estonian service provider for accounting and registered address

## Regulatory Bodies

| Body | Abbreviation | Jurisdiction |
|------|-------------|-------------|
| Andmekaitse Inspektsioon | AKI | Data protection, GDPR enforcement |
| Tarbijakaitse ja Tehnilise Järelevalve Amet | TTJA | Consumer protection |
| Maksu- ja Tolliamet | EMTA | Tax administration |
| Äriregistri osakond | RIK | Company registration |
| Finantsinspektsioon | FI | Financial services regulation |

## Common Compliance Gaps for SaaS Startups

1. **Missing InfoTS disclosures** — SaaS landing page must display provider identity, registry code, VAT number
2. **No withdrawal right disclosure** — Consumer distance SaaS must disclose the 14-day withdrawal right under VÕS §§ 53, 56 (subject to statutory exceptions)
3. **Automatic renewal traps** — Must clearly disclose subscription renewal terms
4. **Missing conditional GDPR documentation/notifications** — Missing Art. 30 records of processing, Art. 35 DPIA where high-risk, or Art. 37(7) DPO notification to AKI when a DPO is designated
5. **VAT miscalculation** — EU digital services: VAT at customer's country rate via OSS scheme
6. **No Estonian-language policies** — If targeting Estonian market, policies must be in Estonian

## Useful Legal Resources

- Riigi Teataja (State Gazette): https://www.riigiteataja.ee/
- AKI (Data Protection): https://www.aki.ee/
- EMTA (Tax Board): https://www.emta.ee/
- Äriregister (Business Register): https://ariregister.rik.ee/
- Tarbijakaitse ja Tehnilise Järelevalve Amet (TTJA, Consumer Protection): https://ttja.ee/
