# Test Runner Guide - High Tech Literacy Persona Testing

## Overview

This guide explains how to run all test scenarios with the highest tech literacy persona (Eliza - QA Engineer) and generate comprehensive results documents.

## Quick Start

```bash
# Run all tests and generate a timestamped results document
rails runner app/scripts/run_all_tests_with_high_tech_persona.rb

# Or specify a custom output filename
rails runner app/scripts/run_all_tests_with_high_tech_persona.rb comprehensive_test_results.md
```

## What It Does

The script:

1. **Runs all test scenarios** defined in `app/scripts/test_scenarios.rb`
2. **Uses the highest tech literacy persona** (Eliza - QA Engineer, Tech Literacy: 10/10)
3. **Collects detailed results** for each test including:
   - Step-by-step actions
   - Thought process for each step
   - Pass/fail status
   - Error details if any
   - Duration metrics
4. **Generates a markdown document** with:
   - Summary statistics
   - Detailed results for each test
   - Complete step-by-step breakdown
   - Thought history
   - Error logs

## Test Scenarios Included

### Books to Scrape
- Find and add a specific book to basket
- Navigate to a category
- Find the most expensive book

### The Internet
- Login form submission
- Checkbox interactions
- Dropdown selection
- Dynamic content loading
- File upload

### Example Domain
- Basic page reading

### HTML5 Test Pages
- Navigate and find feature information

### Wikipedia
- Search for articles
- Navigate categories

### MDN Web Docs
- Find documentation for specific methods

## Output Format

Results are saved to `docs/test_results/[filename].md` and include:

### Summary Section
- Total tests run
- Pass/fail counts
- Pass rate percentage
- Error count

### Detailed Results
For each test:
- **Status:** ✅ Pass / ❌ Fail / ⚠️ Error
- **Goal:** The task objective
- **URL:** Starting URL
- **Difficulty:** easy/medium/hard
- **Duration:** Execution time
- **Steps Taken:** Complete breakdown with:
  - Thought process
  - Action taken
  - Target element
  - Text typed (if applicable)
  - URL changes
  - Feedback received
  - Errors encountered
- **Final Status:** Completion status and reason
- **Statistics:** Step count and timing

## Example Output Structure

```markdown
# Test Results: Highest Tech Literacy Persona

**Generated:** 2025-01-05 12:34:56
**Persona:** Eliza (QA Engineer) - Tech Literacy: 10/10, Patience: 10/10

## Summary

| Metric | Count |
|--------|-------|
| **Total Tests** | 15 |
| **Passed** | 12 |
| **Failed** | 2 |
| **Errors** | 1 |
| **Pass Rate** | 80.0% |

## Detailed Test Results

### Test 1: Books to Scrape - find_and_add_book
**Status:** ✅ PASS

[Detailed breakdown of all steps...]
```

## Notes

- Each test runs sequentially (one at a time)
- There's a 1-second delay between tests to avoid rate limiting
- Tests that fail or error will still be documented with full details
- The script will continue even if individual tests fail
- Execution time can vary significantly based on:
  - Network speed
  - Site responsiveness
  - Complexity of the task
  - Number of steps required

## Troubleshooting

If you encounter issues:

1. **Gem not installed:** Run `bundle install` first
2. **Database errors:** Ensure migrations are run: `rails db:migrate`
3. **Browser errors:** Check that Chromium/Ferrum dependencies are installed
4. **Timeouts:** Some tests may take longer - the script will continue with the next test

## Customization

To modify which scenarios are tested, edit `app/scripts/test_scenarios.rb`.

To test with a different persona, modify the `HIGH_TECH_PERSONA` constant in the script (though the persona name "HIGH_TECH_PERSONA" suggests it's for high tech literacy).


