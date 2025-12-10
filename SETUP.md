# Mission Control Dashboard Setup Guide

## Prerequisites

- Ruby 3.3.6 (check with `ruby -v`)
- PostgreSQL (see installation instructions below)
- Node.js (for Tailwind CSS)
- OpenAI API key

### Installing PostgreSQL on macOS

If PostgreSQL is not installed:

```bash
# Install PostgreSQL via Homebrew
brew install postgresql@16

# Start PostgreSQL service
brew services start postgresql@16

# Add PostgreSQL to your PATH permanently (add to ~/.zshrc)
echo 'export PATH="/opt/homebrew/opt/postgresql@16/bin:$PATH"' >> ~/.zshrc
source ~/.zshrc

# Verify installation
psql --version
```

**Note:** If you installed PostgreSQL@16, you may also need to set these for the `pg` gem:
```bash
export LDFLAGS="-L/opt/homebrew/opt/postgresql@16/lib"
export CPPFLAGS="-I/opt/homebrew/opt/postgresql@16/include"
```

## Initial Setup

### 1. Install Dependencies

```bash
bundle install
```

### 2. Set Up Environment Variables

Create a `.env` file in the project root (or export them in your shell):

```bash
OPENAI_API_KEY=your_openai_api_key_here
```

**Note:** The app uses `dotenv-rails` gem, so `.env` files are automatically loaded in development.

### 3. Set Up Database

```bash
# Create the database
bin/rails db:create

# Run migrations (creates audits and audit_steps tables)
bin/rails db:migrate

# If you need to set up Solid Queue, Cache, and Cable databases:
bin/rails solid_queue:install
bin/rails solid_cache:install
bin/rails solid_cable:install
bin/rails db:migrate
```

### 4. Install JavaScript Dependencies (if needed)

```bash
bin/rails tailwindcss:build
```

## Running the Application

### Option 1: Development Mode (Recommended)

This runs the web server, Tailwind CSS watcher, and optionally Solid Queue:

```bash
# Set SOLID_QUEUE_IN_PUMA to run jobs in the same process as the web server
export SOLID_QUEUE_IN_PUMA=true

# Start all services
bin/dev
```

This will start:
- Web server on http://localhost:3000
- Tailwind CSS watcher
- Solid Queue (inside Puma if `SOLID_QUEUE_IN_PUMA=true`)

### Option 2: Separate Processes

If you prefer to run Solid Queue separately:

**Terminal 1 - Web Server:**
```bash
bin/rails server
```

**Terminal 2 - Solid Queue Worker:**
```bash
bin/jobs
```

**Terminal 3 - Tailwind CSS (optional, for CSS changes):**
```bash
bin/rails tailwindcss:watch
```

## Using the Dashboard

1. **Start the application** using one of the methods above

2. **Open your browser** to http://localhost:3000

3. **Create a new audit:**
   - Enter a URL (e.g., `http://books.toscrape.com`)
   - Enter a goal (e.g., `Find the book 'Judo: Seven Steps to Black Belt' and add it to the basket`)
   - Select a persona (Average Andy, Boomer, or Eliza)
   - Click "Start Audit"

4. **Watch the Mission Control dashboard:**
   - The page will show real-time updates via Turbo Streams
   - Logs appear in the terminal-style window on the left
   - Status updates appear at the top
   - Each step is saved to the database as it executes

## Troubleshooting

### Database Connection Issues

If PostgreSQL isn't running:
```bash
# macOS (Homebrew)
brew services start postgresql

# Linux
sudo systemctl start postgresql
```

### Solid Queue Not Processing Jobs

- Make sure `SOLID_QUEUE_IN_PUMA=true` is set, OR
- Make sure `bin/jobs` is running in a separate terminal
- Check `config/queue.yml` for queue configuration

### Turbo Streams Not Updating

- Ensure Action Cable is configured (uses `async` adapter in development by default)
- Check browser console for WebSocket connection errors
- Verify `turbo-rails` gem is installed

### Chromium/Browser Issues

- In Docker: Chromium path is automatically detected at `/usr/bin/chromium`
- Local development: Ferrum will use system Chrome/Chromium
- If browser fails to start, check that Chrome/Chromium is installed

### OpenAI API Errors

- Verify `OPENAI_API_KEY` is set correctly
- Check API key has sufficient credits
- Rate limits: The app automatically retries after 10 seconds on rate limit errors

## Production Deployment

For production, see `config/deploy.yml` for Kamal deployment configuration. Key settings:

- Set `SOLID_QUEUE_IN_PUMA=true` for single-server deployments
- Or run `bin/jobs` on a separate job server
- Ensure PostgreSQL databases are set up for Solid Queue, Cache, and Cable
- Set `RAILS_MASTER_KEY` environment variable

## Database Schema

The migration creates:
- `audits` table: Stores audit runs (url, goal, persona, status, final_result)
- `audit_steps` table: Stores each step (thought, tool, parameters, screenshots, DOM snapshots)

View existing audits:
```bash
bin/rails console
> Audit.all
> Audit.find(1).audit_steps
```

