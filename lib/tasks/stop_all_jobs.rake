require_relative "../../app/models/concerns/audit_statuses"

namespace :audits do
  include AuditStatuses

  desc "Cancel all running audits, clear pending jobs, and kill browser processes"
  task stop_all: :environment do
    include AuditStatuses
    
    puts "\n" + "=" * 80
    puts "🛑 STOPPING ALL BACKGROUND PROCESSES"
    puts "=" * 80
    
    # Step 1: Cancel all running/pending audits
    puts "\n📋 Step 1: Cancelling running audits..."
    
    running_count = Audit.where(status: AuditStatuses::RUNNING).count
    pending_count = Audit.where(status: AuditStatuses::PENDING).count
    
    puts "   Found #{running_count} running audit(s)"
    puts "   Found #{pending_count} pending audit(s)"
    
    if running_count > 0 || pending_count > 0
      cancelled = Audit.where(status: [AuditStatuses::RUNNING, AuditStatuses::PENDING]).update_all(
        status: AuditStatuses::CANCELLED,
        final_result: { status: AuditStatuses::CANCELLED, reason: "Cancelled by admin" }
      )
      puts "✅ Cancelled #{cancelled} audit(s)"
    else
      puts "✅ No audits to cancel"
    end
    
    # Step 2: Clear pending jobs from queue
    puts "\n📋 Step 2: Clearing pending jobs from queue..."
    
    # Mark all unfinished jobs as finished
    jobs_finished = SolidQueue::Job.where(finished_at: nil).update_all(finished_at: Time.current)
    puts "✅ Marked #{jobs_finished} job(s) as finished"
    
    # Delete ready executions
    executions_deleted = SolidQueue::ReadyExecution.delete_all
    puts "✅ Deleted #{executions_deleted} ready execution(s)"
    
    # Delete claimed executions (jobs currently being processed)
    claimed_deleted = SolidQueue::ClaimedExecution.delete_all
    puts "✅ Deleted #{claimed_deleted} claimed execution(s)"
    
    # Step 3: Kill all running/pending jobs in Solid Queue
    puts "\n📋 Step 3: Killing all running jobs..."
    
    begin
      # Delete all claimed executions (jobs currently being processed)
      claimed_deleted = SolidQueue::ClaimedExecution.delete_all
      puts "✅ Deleted #{claimed_deleted} claimed execution(s) (running jobs)"
      
      # Delete all ready executions (pending jobs)
      ready_deleted = SolidQueue::ReadyExecution.delete_all
      puts "✅ Deleted #{ready_deleted} ready execution(s) (pending jobs)"
      
      # Delete all scheduled executions
      scheduled_deleted = SolidQueue::ScheduledExecution.delete_all
      puts "✅ Deleted #{scheduled_deleted} scheduled execution(s)"
      
      # Delete all blocked executions
      blocked_deleted = SolidQueue::BlockedExecution.delete_all
      puts "✅ Deleted #{blocked_deleted} blocked execution(s)"
      
      # Mark all unfinished jobs as finished
      unfinished_jobs = SolidQueue::Job.where(finished_at: nil).count
      if unfinished_jobs > 0
        jobs_finished = SolidQueue::Job.where(finished_at: nil).update_all(finished_at: Time.current)
        puts "✅ Marked #{jobs_finished} unfinished job(s) as finished"
      else
        puts "✅ No unfinished jobs found"
      end
    rescue => e
      puts "⚠️  Error cleaning up jobs: #{e.message}"
    end
    
    # Step 4: Kill orphaned browser processes
    puts "\n📋 Step 4: Cleaning up browser processes..."
    
    begin
      # Find Chromium/Chrome processes related to Ferrum/headless browsers
      # These are typically headless Chrome processes started by Ferrum
      browser_processes = []
      
      # Check for Chromium processes (common on Linux/Docker)
      if system("which pgrep > /dev/null 2>&1")
        chromium_pids = `pgrep -f "chromium|chrome.*headless|chrome.*remote-debugging|chromedriver" 2>/dev/null`.strip.split("\n")
        browser_processes.concat(chromium_pids.map(&:strip).reject(&:empty?))
      end
      
      # Also check for processes on macOS/Windows
      current_pid = Process.pid.to_s
      
      if RUBY_PLATFORM.include?("darwin") || RUBY_PLATFORM.include?("linux")
        # Try ps command for chromium/chrome
        ps_output = `ps aux | grep -iE "chromium|chrome.*headless|chrome.*remote-debugging|chromedriver" | grep -v grep 2>/dev/null`.strip
        if ps_output.present?
          ps_output.split("\n").each do |line|
            pid = line.split(/\s+/)[1]
            # Exclude current process and ensure it's a valid PID
            if pid && pid.match?(/^\d+$/) && pid != current_pid
              browser_processes << pid
            end
          end
        end
        
        # Also check for Ruby processes running AgentRunner (but exclude current Rails process)
        ruby_ps = `ps aux | grep -iE "ruby.*agent|ruby.*audit|ruby.*job" | grep -v grep | grep -v "rails.*rake" | grep -v "rake.*audits:stop" 2>/dev/null`.strip
        if ruby_ps.present?
          ruby_ps.split("\n").each do |line|
            pid = line.split(/\s+/)[1]
            # Exclude current process and Rails/rake processes
            if pid && pid.match?(/^\d+$/) && pid != current_pid
              # Double check it's not a Rails process
              cmd_line = line.split(/\s+/)[10..-1].join(" ")
              unless cmd_line.include?("rails") || cmd_line.include?("rake") || cmd_line.include?("stop_all")
                browser_processes << pid
              end
            end
          end
        end
      end
      
      browser_processes.uniq!
      
      # Filter out current process one more time (safety check)
      browser_processes = browser_processes.reject { |pid| pid.to_s == current_pid }
      
      if browser_processes.any?
        puts "   Found #{browser_processes.length} process(es) to kill (excluding current process #{current_pid}):"
        browser_processes.each do |pid|
          begin
            # Final safety check - don't kill ourselves
            if pid.to_s == current_pid
              puts "   ⚠️  Skipping current process #{pid}"
              next
            end
            
            Process.kill("TERM", pid.to_i)
            puts "   ✅ Sent TERM signal to process #{pid}"
          rescue Errno::ESRCH
            puts "   ⚠️  Process #{pid} already terminated"
          rescue => e
            puts "   ⚠️  Error killing process #{pid}: #{e.message}"
          end
        end
        
        # Wait a moment for graceful shutdown
        sleep(2)
        
        # Force kill any remaining processes
        browser_processes.each do |pid|
          begin
            # Safety check - don't kill ourselves
            if pid.to_s == current_pid
              next
            end
            
            Process.kill("KILL", pid.to_i)
            puts "   🔪 Force killed process #{pid}"
          rescue Errno::ESRCH
            # Process already gone, ignore
          rescue => e
            puts "   ⚠️  Error force killing process #{pid}: #{e.message}"
          end
        end
        
        puts "✅ Browser/agent processes cleaned up"
      else
        puts "✅ No browser/agent processes found"
      end
    rescue => e
      puts "⚠️  Error cleaning up browser processes: #{e.message}"
      puts "   You may need to manually kill browser processes"
    end
    
    # Step 5: Clean up Solid Queue processes
    puts "\n📋 Step 5: Cleaning up Solid Queue processes..."
    
    begin
      # Delete ALL process records (they'll be recreated when workers restart)
      all_processes = SolidQueue::Process.delete_all
      puts "✅ Deleted #{all_processes} Solid Queue process record(s)"
    rescue => e
      puts "⚠️  Error cleaning up Solid Queue processes: #{e.message}"
    end
    
    # Step 6: Kill any Ruby processes running jobs/agents
    puts "\n📋 Step 6: Killing Ruby job/agent processes..."
    
    begin
      ruby_processes = []
      
      current_pid = Process.pid.to_s
      
      if RUBY_PLATFORM.include?("darwin") || RUBY_PLATFORM.include?("linux")
        # Find Ruby processes that might be running jobs
        # Exclude Rails/rake processes to avoid killing ourselves
        ps_output = `ps aux | grep -iE "ruby.*bin/jobs|ruby.*solid_queue|ruby.*run_audit|ruby.*agent_runner" | grep -v grep | grep -v "rails.*rake" | grep -v "rake.*audits" 2>/dev/null`.strip
        if ps_output.present?
          ps_output.split("\n").each do |line|
            parts = line.split(/\s+/)
            pid = parts[1]
            cmd_line = parts[10..-1].join(" ")
            
            if pid && pid.match?(/^\d+$/)
              # Only kill if it's not the current process and not a Rails/rake process
              if pid != current_pid && !cmd_line.include?("rails") && !cmd_line.include?("rake")
                ruby_processes << pid
              end
            end
          end
        end
      end
      
      if ruby_processes.any?
        puts "   Found #{ruby_processes.length} Ruby job process(es) to kill:"
        ruby_processes.each do |pid|
          begin
            Process.kill("TERM", pid.to_i)
            puts "   ✅ Sent TERM signal to Ruby process #{pid}"
          rescue Errno::ESRCH
            puts "   ⚠️  Process #{pid} already terminated"
          rescue => e
            puts "   ⚠️  Error killing process #{pid}: #{e.message}"
          end
        end
        
        sleep(1)
        
        # Force kill if needed
        ruby_processes.each do |pid|
          begin
            Process.kill("KILL", pid.to_i)
            puts "   🔪 Force killed Ruby process #{pid}"
          rescue Errno::ESRCH
            # Already gone
          rescue => e
            puts "   ⚠️  Error force killing process #{pid}: #{e.message}"
          end
        end
        
        puts "✅ Ruby job processes cleaned up"
      else
        puts "✅ No Ruby job processes found"
      end
    rescue => e
      puts "⚠️  Error cleaning up Ruby processes: #{e.message}"
    end
    
    puts "\n" + "=" * 80
    puts "✅ ALL BACKGROUND PROCESSES STOPPED"
    puts "=" * 80
    puts "\n💡 You can now start new audits without conflicts."
  end
  
  desc "Kill all Chromium/Chrome browser processes (use with caution)"
  task kill_browsers: :environment do
    puts "\n🛑 Killing all Chromium/Chrome browser processes..."
    
    begin
      killed_count = 0
      
      # Try different methods based on platform
      if system("which pkill > /dev/null 2>&1")
        # Linux/macOS with pkill
        system("pkill -f 'chromium|chrome.*headless|chrome.*remote-debugging' 2>/dev/null")
        killed_count += 1
      elsif system("which taskkill > /dev/null 2>&1")
        # Windows
        system("taskkill /F /IM chrome.exe /T 2>nul")
        system("taskkill /F /IM chromium.exe /T 2>nul")
        killed_count += 1
      end
      
      # Also try ps + kill for more control
      if RUBY_PLATFORM.include?("darwin") || RUBY_PLATFORM.include?("linux")
        ps_output = `ps aux | grep -i "chromium\\|chrome.*headless\\|chrome.*remote-debugging" | grep -v grep 2>/dev/null`.strip
        if ps_output.present?
          ps_output.split("\n").each do |line|
            pid = line.split(/\s+/)[1]
            if pid && pid.match?(/^\d+$/)
              begin
                Process.kill("KILL", pid.to_i)
                killed_count += 1
                puts "   🔪 Killed process #{pid}"
              rescue => e
                puts "   ⚠️  Error killing process #{pid}: #{e.message}"
              end
            end
          end
        end
      end
      
      if killed_count > 0
        puts "✅ Killed browser processes"
      else
        puts "✅ No browser processes found"
      end
    rescue => e
      puts "❌ Error killing browser processes: #{e.message}"
    end
  end
end

