namespace :jobs do
  desc "Move scheduled jobs to ready if they're due"
  task promote_scheduled: :environment do
    promoted = 0
    SolidQueue::ScheduledExecution.where("scheduled_at <= ?", Time.current).find_each do |se|
      next if SolidQueue::ReadyExecution.exists?(job_id: se.job_id)
      next if se.job.finished_at
      
      SolidQueue::ReadyExecution.create!(
        job_id: se.job_id,
        queue_name: se.queue_name,
        priority: se.priority
      )
      promoted += 1
    end
    
    puts "✅ Promoted #{promoted} scheduled job(s) to ready"
  end
  
  desc "Fix stuck jobs (jobs with scheduled_at in past but no ready execution)"
  task fix_stuck: :environment do
    puts "🔍 Looking for stuck jobs..."
    
    stuck_jobs = SolidQueue::Job.where(finished_at: nil)
                                .where("scheduled_at <= ?", Time.current)
                                .where.not(id: SolidQueue::ReadyExecution.select(:job_id))
                                .where.not(id: SolidQueue::ClaimedExecution.select(:job_id))
    
    count = stuck_jobs.count
    puts "   Found #{count} stuck job(s)"
    
    if count > 0
      promoted = 0
      stuck_jobs.find_each do |job|
        begin
          SolidQueue::ReadyExecution.create!(
            job_id: job.id,
            queue_name: job.queue_name,
            priority: job.priority || 0
          )
          promoted += 1
          puts "   ✅ Promoted job #{job.id} (#{job.class_name})"
        rescue => e
          puts "   ⚠️  Failed to promote job #{job.id}: #{e.message}"
        end
      end
      
      puts "✅ Promoted #{promoted} stuck job(s) to ready"
    else
      puts "✅ No stuck jobs found"
    end
  end
end

