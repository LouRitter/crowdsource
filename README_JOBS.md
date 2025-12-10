# Job Worker Setup

## Problem
Jobs are being enqueued but not processed. You need a job worker running.

## Solution 1: Run Jobs in Puma (Easiest)

**Stop your current Rails server**, then restart it with:

```bash
SOLID_QUEUE_IN_PUMA=true bin/rails server
```

This runs the job worker inside the web server process, so you only need one process.

## Solution 2: Use bin/dev (Recommended for Development)

Run:

```bash
bin/dev
```

This starts all processes including the job worker automatically.

## Solution 3: Manual Job Worker

If you're running `bin/rails server` manually, open a **second terminal** and run:

```bash
bin/jobs
```

## Verify It's Working

After starting with one of the above methods, you should see output like:

```
🚀 RunAuditJob.perform called for audit_id: 19
✅ Audit found: 19 - switch to dark mode...
🎯 AgentRunner#run called
...
```

If you don't see this output, the job worker isn't running.

