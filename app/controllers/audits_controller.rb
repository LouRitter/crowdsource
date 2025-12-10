class AuditsController < ApplicationController
  include AuditStatuses
  
  def new
    @audit = Audit.new
  end

  def show
    @audit = Audit.find(params[:id])
  end

  def create
    begin
      @audit = Audit.create!(
        url: params[:audit][:url],
        goal: params[:audit][:goal],
        persona_key: params[:audit][:persona_key] || "average_joe"
      )

      # Check if we should run synchronously (for development/debugging)
      # or if the queue adapter isn't working
      run_sync = params[:sync] == "true" || ENV["RUN_AUDITS_SYNC"] == "true"
      
      # Also check if job workers are running - if not, run synchronously
      begin
        if defined?(SolidQueue)
          active_workers = SolidQueue::Process.where("last_heartbeat_at > ?", 1.minute.ago).count
          if active_workers == 0 && !run_sync
            Rails.logger.warn "⚠️  No active job workers found! Running audit synchronously."
            puts "⚠️  No active job workers found! Running audit synchronously."
            run_sync = true
          elsif active_workers > 0 && !run_sync
            # Check if dispatcher is working - if jobs are stuck, run sync
            stuck_jobs = SolidQueue::Job.where(finished_at: nil)
                                       .where("scheduled_at <= ?", Time.current)
                                       .where.not(id: SolidQueue::ReadyExecution.select(:job_id))
                                       .where.not(id: SolidQueue::ClaimedExecution.select(:job_id))
                                       .where("created_at > ?", 2.minutes.ago)
                                       .count
            if stuck_jobs > 0
              Rails.logger.warn "⚠️  Found #{stuck_jobs} stuck job(s)! Running audit synchronously."
              puts "⚠️  Found #{stuck_jobs} stuck job(s)! Running audit synchronously."
              run_sync = true
            end
          end
        end
      rescue => e
        Rails.logger.warn "Could not check job worker status: #{e.message}"
      end
      
      if run_sync
        # Run synchronously for immediate feedback
        Rails.logger.info "🔄 Running audit synchronously for audit #{@audit.id}"
        puts "🔄 Running audit synchronously for audit #{@audit.id}"
        STDOUT.flush
        RunAuditJob.perform_now(@audit.id)
      else
        # Enqueue the job
        job = RunAuditJob.perform_later(@audit.id)
        
        # Log job enqueue for debugging
        Rails.logger.info "📤 Enqueued RunAuditJob for audit #{@audit.id}, job_id: #{job.job_id rescue 'unknown'}"
        puts "📤 Enqueued RunAuditJob for audit #{@audit.id}, job_id: #{job.job_id rescue 'unknown'}"
        STDOUT.flush
        
        # Check if job was actually enqueued and promote if stuck
        if defined?(SolidQueue)
          begin
            # Find the SolidQueue job record
            solid_job = SolidQueue::Job.find_by(active_job_id: job.job_id) rescue nil
            if solid_job
              # Check if job is stuck (has scheduled_at in past but no ready execution)
              if solid_job.scheduled_at && solid_job.scheduled_at <= Time.current
                ready_exists = SolidQueue::ReadyExecution.exists?(job_id: solid_job.id)
                claimed_exists = SolidQueue::ClaimedExecution.exists?(job_id: solid_job.id)
                
                unless ready_exists || claimed_exists
                  Rails.logger.warn "⚠️  Job #{solid_job.id} is stuck! Promoting to ready..."
                  puts "⚠️  Job #{solid_job.id} is stuck! Promoting to ready..."
                  STDOUT.flush
                  
                  # Manually promote to ready
                  SolidQueue::ReadyExecution.create!(
                    job_id: solid_job.id,
                    queue_name: solid_job.queue_name,
                    priority: solid_job.priority || 0
                  )
                  puts "✅ Job promoted to ready execution"
                  STDOUT.flush
                end
              end
            end
            
            pending_jobs = SolidQueue::Job.where(finished_at: nil).where("created_at > ?", 1.minute.ago).count
            Rails.logger.info "📊 Pending jobs in queue: #{pending_jobs}"
            puts "📊 Pending jobs in queue: #{pending_jobs}"
            STDOUT.flush
          rescue => e
            Rails.logger.error "Error checking/promoting job: #{e.message}"
            puts "⚠️  Error checking job status: #{e.message}"
            STDOUT.flush
          end
        end
      end

      redirect_to audit_path(@audit)
    rescue => e
      Rails.logger.error "❌ Error creating audit: #{e.message}"
      Rails.logger.error e.backtrace.join("\n")
      puts "❌ Error creating audit: #{e.message}"
      puts e.backtrace.first(5).join("\n")
      
      @audit ||= Audit.new(
        url: params[:audit][:url],
        goal: params[:audit][:goal],
        persona_key: params[:audit][:persona_key] || "average_joe"
      )
      
      flash[:error] = "Failed to start audit: #{e.message}"
      render :new, status: :unprocessable_entity
    end
  end
  
  def steps
    @audit = Audit.find(params[:id])
    steps = @audit.audit_steps.order(:step_number).map do |step|
      {
        step_number: step.step_number,
        thought: step.thought,
        tool_used: step.tool_used,
        feedback: step.feedback,
        url_before: step.url_before,
        url_after: step.url_after,
        screenshot_base64: step.screenshot_base64
      }
    end
    
    render json: steps
  end
  
  def cancel
    @audit = Audit.find(params[:id])
    if @audit.running? || @audit.pending?
      # Update status to cancelled - this will be checked by AgentRunner and RunAuditJob
      @audit.update(status: AuditStatuses::CANCELLED, final_result: { status: AuditStatuses::CANCELLED, reason: "Cancelled by user" })
      
      # Broadcast status update
      Turbo::StreamsChannel.broadcast_update_to(
        @audit,
        target: "audit_status",
        html: "Cancelled"
      )
      
      render json: { status: "cancelled" }
    else
      render json: { error: "Audit is not running or pending" }, status: :unprocessable_entity
    end
  end
  
  def retry
    @audit = Audit.find(params[:id])
    
    if @audit.pending? || @audit.failed? || @audit.cancelled?
      # Reset to pending and enqueue again
      @audit.update(status: AuditStatuses::PENDING)
      
      # Try to run the job
      begin
        job = RunAuditJob.perform_later(@audit.id)
        Rails.logger.info "🔄 Retried RunAuditJob for audit #{@audit.id}, job_id: #{job.job_id rescue 'unknown'}"
        
        render json: { status: "retried", message: "Audit job re-queued" }
      rescue => e
        Rails.logger.error "❌ Error retrying audit: #{e.message}"
        render json: { error: "Failed to retry audit: #{e.message}" }, status: :unprocessable_entity
      end
    else
      render json: { error: "Can only retry pending, failed, or cancelled audits" }, status: :unprocessable_entity
    end
  end
end

