output "vpc_id" {
  description = "ID da VPC criada para o ambiente de homologacao."
  value       = aws_vpc.main.id
}

output "cluster_name" {
  description = "Nome do cluster Amazon EKS."
  value       = aws_eks_cluster.main.name
}

output "cluster_endpoint" {
  description = "Endpoint da API do Kubernetes no EKS."
  value       = aws_eks_cluster.main.endpoint
}

output "rds_address" {
  description = "Endereco privado do PostgreSQL para colocar no ConfigMap do Tomcat."
  value       = aws_db_instance.postgres.address
}

output "rds_port" {
  description = "Porta do banco PostgreSQL."
  value       = aws_db_instance.postgres.port
}

output "configure_kubectl" {
  description = "Comando para configurar o kubectl apontando para este cluster EKS."
  value       = "aws eks update-kubeconfig --region ${var.aws_region} --name ${aws_eks_cluster.main.name}"
}
