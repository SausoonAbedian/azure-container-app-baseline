# AWS equivalents (concepts only)

This project runs on Azure only. Nothing here was built or tested on AWS. The table is a concept mapping, for
discussing the design with someone who knows AWS.

| Azure, in this project | Closest AWS concept |
|---|---|
| Resource group with tags | Tags plus a CloudFormation stack or resource group |
| Azure Container Registry | Amazon ECR |
| Container Apps (consumption, scale to zero) | AWS App Runner, or ECS on Fargate (Fargate does not scale to zero by itself) |
| System-assigned managed identity | IAM role attached to the service (task role) |
| `AcrPull` role on the registry | IAM policy allowing `ecr:GetDownloadUrlForLayer` and related actions (execution role) |
| Key Vault with RBAC, Key Vault reference | AWS Secrets Manager, secret injected into the task definition |
| Azure SQL, Entra authentication only, contained user for the identity | Amazon RDS for SQL Server; IAM database authentication exists for MySQL and PostgreSQL, not for SQL Server |
| Azure SQL serverless free offer with auto-pause | Aurora Serverless v2 (scales to 0 ACUs on supported engines), not SQL Server |
| Application Insights and Log Analytics, KQL | CloudWatch Logs and Logs Insights, AWS X-Ray |
| Budget with alerts | AWS Budgets |
| Key Vault soft-delete and purge | Secrets Manager recovery window and force delete |
