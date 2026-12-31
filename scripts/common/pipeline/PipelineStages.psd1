@{
    # The stages of the one-run cluster deployment, in the order they run. One table for every CI/CD platform: the one-run pipeline of GitHub Actions
    # (pipelines/github-actions/deploy-cluster.yml) reads it through Resolve-AzlPipelineStage.ps1, and the GitLab CI and Azure DevOps one-run pipelines
    # are to read it the same way when they are built (pipelines/PARITY.md says what exists today).
    #
    #   Id          the name used by the start-at and stop-after choices, on every platform
    #   Number      the number in front of the job name, so the run page reads in order
    #   Name        what the stage does, in plain words
    #   EntryPoint  the script the stage runs (the pipeline files call it; this table only names it)
    #   PlanMode    the mode of the stage's own pipeline that changes nothing
    #   DeployMode  the mode of the stage's own pipeline that does the work
    #   Condition   the stage applies only when this key of the infrastructure file has this value (absent: it always applies)
    #   Produces    the pipeline artifact a later stage reads
    Stages           = @(
        @{
            Id         = 'ztp'
            Number     = 1
            Name       = 'Install the operating system (zero touch provisioning)'
            EntryPoint = 'azurelocal-ztp: scripts/simplified-provisioning/Invoke-ZtpEnvironment.ps1'
            PlanMode   = 'Plan'
            DeployMode = 'Execute'
            Condition  = @{ Key = 'scenario.os_install'; Equals = 'simplified' }
            Produces   = 'ztp-handoff'
        }
        @{
            Id         = 'os-configuration'
            Number     = 2
            Name       = 'Configure the operating system'
            EntryPoint = 'scripts/deploy/04-cluster-deployment/phase-03-os-configuration/Invoke-AzureLocalOsConfiguration.ps1'
            PlanMode   = 'Plan'
            DeployMode = 'Apply'
            Produces   = 'os-configuration-report'
        }
        @{
            Id         = 'pre-cluster-verification'
            Number     = 3
            Name       = 'Check the machines before the cluster is deployed'
            EntryPoint = 'scripts/deploy/04-cluster-deployment/phase-05-cluster-deployment/Invoke-AzureLocalPreClusterVerification.ps1'
            PlanMode   = 'Plan'
            DeployMode = 'Verify'
            Produces   = 'pre-cluster-verification'
        }
        @{
            Id         = 'cluster-deployment'
            Number     = 4
            Name       = 'Deploy the cluster (Validate, then Deploy)'
            EntryPoint = 'scripts/deploy/04-cluster-deployment/phase-05-cluster-deployment/Invoke-AzureLocalArmDeployment.ps1'
            PlanMode   = 'Plan'
            DeployMode = 'ValidateAndDeploy'
        }
        @{
            Id         = 'post-deployment'
            Number     = 5
            Name       = 'Post-deployment'
            EntryPoint = 'scripts/deploy/04-cluster-deployment/phase-06-post-deployment/Invoke-AzureLocalPostDeployment.ps1'
            PlanMode   = 'Plan'
            DeployMode = 'Apply'
        }
    )
    # Where a run stops when nobody chooses: after the cluster is deployed. Post-deployment runs when it is chosen.
    DefaultStopAfter = 'cluster-deployment'
    # The value of start-at that means "the first stage that applies to this infrastructure file".
    FirstStage       = 'first'
}
