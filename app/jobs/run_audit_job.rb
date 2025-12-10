class RunAuditJob < ApplicationJob
  include AuditStatuses

  queue_as :default
  
  # Only process one job at a time to prevent browser conflicts
  # This ensures each audit gets exclusive browser access
  retry_on StandardError, wait: 5, attempts: 3

  def perform(audit_id)
    puts "\n" + "=" * 80
    puts "🚀 RunAuditJob.perform called for audit_id: #{audit_id}"
    puts "   Time: #{Time.current}"
    puts "   Process ID: #{Process.pid}"
    puts "=" * 80
    STDOUT.flush
    
    Rails.logger.info "🚀 RunAuditJob.perform called for audit_id: #{audit_id}"
    
    # CRITICAL: Check if job worker is actually running
    puts "🔍 Checking job worker status..."
    STDOUT.flush
    
    # Check if Solid Queue processes are running
    begin
      active_processes = SolidQueue::Process.where("last_heartbeat_at > ?", 1.minute.ago).count
      puts "   Active Solid Queue processes: #{active_processes}"
      STDOUT.flush
      
      if active_processes == 0
        puts "⚠️  WARNING: No active Solid Queue processes found!"
        puts "   Make sure you have either:"
        puts "   1. Set SOLID_QUEUE_IN_PUMA=true and restarted the server, OR"
        puts "   2. Run 'bin/jobs' in a separate terminal"
        STDOUT.flush
      end
    rescue => e
      puts "⚠️  Could not check Solid Queue status: #{e.message}"
      STDOUT.flush
    end
    
    begin
      audit = Audit.find(audit_id)
      puts "✅ Audit found: #{audit.id} - #{audit.goal[0..50]}..."
      
      # Check if already cancelled
      if audit.cancelled?
        puts "⚠️ Audit already cancelled, skipping"
        return
      end
      
      puts "📝 Updating audit status to 'running'..."
      audit.update(status: AuditStatuses::RUNNING)
      puts "✅ Status updated"

      puts "📡 Broadcasting 'Running' status..."
      Turbo::StreamsChannel.broadcast_update_to(
        audit,
        target: "audit_status",
        html: "Running..."
      )
      puts "✅ Status broadcast sent"

      puts "🤖 Initializing AgentRunner..."
      runner = AgentRunner.new(audit_record: audit)
      puts "✅ AgentRunner initialized"
      
      puts "🏃 Starting runner.run..."
      runner.run
      puts "✅ runner.run completed"
      
      # Update final status if not already set
      audit.reload
      unless audit.cancelled? || audit.failed?
        final_status = runner.instance_variable_get(:@final_status) || { status: AuditStatuses::COMPLETED }
        puts "💾 Saving final status: #{final_status[:status]}"
        
        # Map completion statuses to audit statuses
        audit_status = case final_status[:status]
        when CompletionStatuses::COMPLETED, CompletionStatuses::LIKELY_COMPLETED
          AuditStatuses::COMPLETED
        when AuditStatuses::CANCELLED
          AuditStatuses::CANCELLED
        else
          AuditStatuses::FAILED
        end
        
        audit.update(status: audit_status, final_result: final_status)
        
        puts "📡 Broadcasting final status..."
        Turbo::StreamsChannel.broadcast_update_to(
          audit,
          target: "audit_status",
          html: audit_status.capitalize
        )
        puts "✅ Final status broadcast sent"
      end
      
      # CRITICAL: Ensure browser is closed even if runner.run didn't complete properly
      # This prevents browser instances from blocking future audits
      begin
        browser_service = runner.instance_variable_get(:@browser_service)
        if browser_service
          puts "🧹 Ensuring browser service is closed..."
          browser_service.quit
          puts "✅ Browser service closed"
        end
      rescue => browser_error
        puts "⚠️ Error closing browser in job: #{browser_error.message}"
      end
      
      puts "=" * 80
      puts "✅ RunAuditJob completed successfully"
      puts "=" * 80 + "\n"
    rescue => e
      puts "\n" + "=" * 80
      puts "❌ ERROR in RunAuditJob: #{e.class} - #{e.message}"
      puts "   #{e.backtrace.first(10).join("\n   ")}"
      puts "=" * 80 + "\n"
      
      # CRITICAL: Ensure browser is closed even on error
      # This prevents browser instances from blocking future audits
      begin
        if defined?(runner) && runner
          browser_service = runner.instance_variable_get(:@browser_service)
          if browser_service
            puts "🧹 Cleaning up browser service after error..."
            browser_service.quit
            puts "✅ Browser service closed"
          end
        end
      rescue => browser_error
        puts "⚠️ Error closing browser after exception: #{browser_error.message}"
      end
      
      begin
        audit = Audit.find(audit_id)
        audit.reload
        unless audit.cancelled?
          audit.update(status: AuditStatuses::FAILED, final_result: { error: e.message, backtrace: e.backtrace.first(5) })
          Turbo::StreamsChannel.broadcast_update_to(
            audit,
            target: "audit_status",
            html: "Failed"
          )
        end
      rescue => inner_error
        puts "❌ Failed to update audit status: #{inner_error.message}"
      end
      raise
    end
  end
end



