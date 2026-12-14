# Ambiente de Homologação na AWS (EKS + RDS + Observabilidade)

Repositório criado para preparar um ambiente de homologação na AWS usando **Terraform**, **Kubernetes (Amazon EKS)**, **PostgreSQL gerenciado (Amazon RDS)**, monitoramento com **Prometheus + Grafana** e validação automática no **GitHub Actions**.

---

## Desenho da Solução

A ideia foi separar a camada de entrada pública da camada onde rodam a aplicação e o banco de dados:

1. **Rede (`terraform/network.tf`):** uma VPC (`10.0.0.0/16`) distribuída em 2 zonas de disponibilidade (AZs).
   - **2 subnets públicas:** recebem o Internet Gateway, o Load Balancer do serviço Tomcat e 1 NAT Gateway (optei por 1 NAT Gateway único para conter custos em homologação; em produção o ideal é 1 por AZ).
   - **2 subnets privadas:** recebem os worker nodes do cluster EKS e a instância do PostgreSQL no RDS, sem acesso direto pela internet.
2. **Kubernetes (`terraform/eks.tf` + `k8s/`):** cluster Amazon EKS com node group de 2 instâncias `t3.medium` (escalando entre 1 e 3) rodando os pods do Tomcat no namespace `homologacao` (2 réplicas iniciais com HPA até 4).
3. **Banco de dados (`terraform/rds.tf`):** Amazon RDS PostgreSQL 16 (`db.t4g.micro`, Single-AZ para homologação) com disco criptografado e Security Group liberando a porta `5432` exclusivamente para o Security Group do cluster EKS.
4. **Observabilidade (`monitoring/`):** instalação do `kube-prometheus-stack` via Helm no namespace `monitoring` (Prometheus + Alertmanager + Grafana), junto de um `ServiceMonitor` pronto para coletar métricas da API Java quando o endpoint Prometheus estiver exposto, e acesso ao Grafana via `kubectl port-forward` (sem expor painel administrativo em IP público).
5. **Integração com GitHub (`.github/workflows/ci.yml`):** a cada push ou pull request na branch `main`, o GitHub Actions valida formatação e sintaxe do Terraform (`fmt` e `validate`) e verifica a sintaxe dos manifests YAML de Kubernetes.

```mermaid
flowchart LR
  User["Usuário / QA"] -->|"HTTP :80"| LB["AWS Load Balancer (Subnets Públicas)"]

  subgraph VPC["VPC 10.0.0.0/16 (2 AZs)"]
    subgraph Pub["Subnets Públicas"]
      LB
      NAT["1 NAT Gateway (saída internet)"]
    end

    subgraph Priv["Subnets Privadas"]
      subgraph EKS["Amazon EKS (2x t3.medium)"]
        App["Deployment: tomcat-api (2 réplicas, :8080)"]
        Mon["kube-prometheus-stack (Prometheus + Grafana)"]
        Mon -->|"ServiceMonitor / port-forward"| App
      end

      RDS[("Amazon RDS PostgreSQL 16 (:5432, criptografado)")]
      App -->|"SG EKS -> RDS :5432"| RDS
    end

    LB --> App
    Priv --> NAT
  end
```

---

## Estrutura do Repositório

| Caminho | O que contém |
| --- | --- |
| `terraform/versions.tf` | Versões do Terraform/AWS Provider e tags padrão |
| `terraform/variables.tf` | Variáveis configuráveis (região, tipo de EC2, banco) |
| `terraform/terraform.tfvars.example` | Modelo de variáveis locais (nunca subir `terraform.tfvars`) |
| `terraform/network.tf` | VPC, subnets públicas e privadas em 2 AZs, IGW, NAT Gateway e rotas |
| `terraform/eks.tf` | IAM Roles, cluster Amazon EKS e node group em subnets privadas |
| `terraform/rds.tf` | Subnet group, Security Group restrito e instância RDS PostgreSQL |
| `terraform/outputs.tf` | Saídas úteis (endpoint do cluster, endereço do RDS e comando do `kubectl`) |
| `k8s/` | `Namespace`, `ConfigMap`, `Secret` de exemplo, `Deployment` Tomcat, `Service` e `HPA` |
| `monitoring/` | Values enxutos para `kube-prometheus-stack` e `ServiceMonitor` do Tomcat |
| `.github/workflows/ci.yml` | Esteira de validação de Terraform e manifests YAML |

---

## Como Aplicar Passo a Passo

### Pré-requisitos na máquina
- Terraform `>= 1.6`
- AWS CLI v2 autenticado (`aws configure`) em uma conta de teste
- `kubectl` e `helm` instalados

### 1. Subir a infraestrutura base na AWS (Terraform)
```bash
cd terraform
cp terraform.tfvars.example terraform.tfvars
```
Edite `terraform/terraform.tfvars` e defina uma senha forte em `db_password` (também é possível passar via `export TF_VAR_db_password="sua-senha"`). Depois execute:

```bash
terraform init
terraform plan
terraform apply
```
*(A criação do EKS e do RDS costuma levar de 12 a 18 minutos.)*

Ao final, anote os valores exibidos em **`rds_address`** e **`configure_kubectl`**.

### 2. Conectar o `kubectl` e subir o Tomcat no EKS
Configure o contexto local usando o comando exibido no output do Terraform:
```bash
aws eks update-kubeconfig --region us-east-1 --name app-homologacao-eks
```

Crie o namespace e o Secret com as mesmas credenciais informadas no banco RDS (sem salvar senha no Git):
```bash
kubectl apply -f k8s/namespace.yaml

kubectl create secret generic postgres-credentials \
  --namespace homologacao \
  --from-literal=DB_USER=appuser \
  --from-literal=DB_PASSWORD='SUA_SENHA_AQUI'
```
*(Opcional: para usar arquivo local, copie `k8s/secret.example.yaml` para `k8s/secret.yaml`, que já está no `.gitignore`, preencha a senha e aplique com `kubectl apply -f k8s/secret.yaml`.)*

No arquivo `k8s/configmap.yaml`, substitua `SUBSTITUIR_PELO_RDS_ADDRESS` pelo endereço real exibido no output `rds_address` do Terraform e aplique os manifests:
```bash
kubectl apply -f k8s/configmap.yaml
kubectl apply -f k8s/deployment.yaml
kubectl apply -f k8s/service.yaml
kubectl apply -f k8s/hpa.yaml
```

Acompanhe os pods e aguarde o endereço do Load Balancer:
```bash
kubectl get pods,svc -n homologacao
```

### 3. Subir Prometheus e Grafana (Observabilidade)
Instale a stack oficial via Helm no namespace `monitoring` usando o arquivo de configuração enxuto deste repositório:
```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update

helm upgrade --install kube-prometheus prometheus-community/kube-prometheus-stack \
  --namespace monitoring \
  --create-namespace \
  -f monitoring/values-kube-prometheus-stack.yaml
```

Aplique o `ServiceMonitor` para o Prometheus monitorar o serviço do Tomcat:
```bash
kubectl apply -f monitoring/servicemonitor-tomcat.yaml
```

Para abrir o Grafana localmente sem expor uma URL pública:
```bash
# Descobrir a senha inicial do usuário admin do Grafana
kubectl get secret -n monitoring kube-prometheus-grafana -o jsonpath="{.data.admin-password}" | base64 -d; echo

# Abrir túnel local para o Grafana em http://localhost:3000
kubectl port-forward -n monitoring svc/kube-prometheus-grafana 3000:80
```

### 4. Como limpar tudo ao encerrar os testes
Para não deixar Load Balancers órfãos travando a remoção da VPC, apague primeiro os recursos do Kubernetes e depois destrua a infra com o Terraform:
```bash
kubectl delete -f k8s/
helm uninstall kube-prometheus -n monitoring
cd terraform && terraform destroy
```

---

## O que ficou de fora (escopo de 4 horas / próximos passos)

Como o prazo sugerido foi de 4 horas e não havia deploy ao vivo em conta própria, deixei documentado o que não entrou nesta versão e seria o próximo passo para endurecer esse ambiente:

1. **Remote State do Terraform (S3 + trava):** hoje o state fica local por praticidade para quem for clonar e testar rápido. Em time, configuraria `backend "s3"` com versionamento e `use_lockfile = true`.
2. **Ingress com HTTPS/TLS:** o serviço do Tomcat usa `Service type: LoadBalancer` direto na porta 80 por simplicidade. O passo seguinte seria instalar o AWS Load Balancer Controller, criar certificado no ACM e configurar um `Ingress` com HTTPS.
3. **Gestão automática de segredos e DNS dinâmico:** hoje o operador preenche `rds_address` no `ConfigMap` e cria a `Secret` manualmente antes do `kubectl apply`. Em ambiente real, usaria External Secrets Operator lendo do AWS Secrets Manager e preenchimento automático no deploy.
4. **Probes HTTP e métricas da API Java real:** na imagem base do Tomcat sem `.war` compilado, a rota `/` devolve HTTP 404. Por isso deixei as probes usando `tcpSocket` na porta 8080 para garantir que o container suba sem reiniciar em loop; ao colocar o `.war` da API Java, basta ajustar a probe para `httpGet` (`/actuator/health` ou `/health`) e expor o endpoint `/actuator/prometheus` (ou JMX Exporter) para o `ServiceMonitor`.
5. **Esteira de CD completa:** o GitHub Actions atual valida sintaxe e formatação (`CI`). Faltou adicionar um workflow de build da imagem Docker com o `.war`, push no ECR e deploy no EKS via autenticação OIDC.
6. **Alta disponibilidade completa (produção):** em homologação usei 1 NAT Gateway e RDS Single-AZ para economizar; em produção mudaria para 1 NAT Gateway por AZ e `multi_az = true` no RDS.
7. **Metrics Server para o HPA:** o `HorizontalPodAutoscaler` (`k8s/hpa.yaml`) sobe normalmente, mas no EKS padrão precisa do `metrics-server` instalado no cluster para coletar CPU dos pods e acionar o escalonamento automático.

---

## Uso de IA neste desafio

Estou começando agora em **AWS** e **Terraform** (venho com base maior em Linux, Docker, Python e noções iniciais de Kubernetes e observabilidade), então usei IA de forma ativa neste desafio para montar o desenho inicial e escrever os arquivos de Terraform, Kubernetes, Helm e CI.

Em vez de gerar tudo sem critério, dividi os pedidos por camadas (rede, EKS, RDS, manifests do Tomcat e observabilidade), pedi arquivos `.tf` planos em vez de vários módulos aninhados para conseguir acompanhar melhor, e **pedi explicitamente para a IA revisar o repositório inteiro e propor melhorias** de segurança, custo e funcionamento, além de me explicar os recursos criados.

Exemplos de prompts que usei:
- *"Preciso montar um ambiente de homologação na AWS com Terraform, EKS, RDS PostgreSQL, Tomcat e Prometheus/Grafana. Ainda estou começando em AWS e Terraform, então mantenha os arquivos simples e planos para eu conseguir acompanhar."*
- *"Revise todo o repositório que montamos, aponte o que poderia quebrar se alguém aplicar numa conta AWS real e proponha melhorias de custo, segurança e clareza."*

As principais melhorias que saíram dessa revisão foram:

1. **Adequação de custo para homologação:** usar 1 NAT Gateway único e RDS Single-AZ (`db.t4g.micro`), mantendo 2 subnets públicas e 2 privadas e deixando documentado no README o que mudaria para produção.
2. **Probes do Tomcat sem `.war`:** na revisão foi apontado que `httpGet` em `/` retornaria HTTP 404 na imagem padrão do Tomcat sem aplicação empacotada, fazendo o pod falhar no healthcheck. Ajustei para `tcpSocket` na porta `8080`, com comentário no `deployment.yaml` indicando onde trocar para `/actuator/health` quando o `.war` existir.
3. **Credenciais fora do Git:** evitar senhas fixas em código, usando `terraform.tfvars` (no `.gitignore`) e `k8s/secret.example.yaml` com instrução via `kubectl create secret generic`.
4. **Validação local e no CI:** rodar `terraform fmt -check`, `terraform validate` e checagem de sintaxe YAML via Python (PyYAML) localmente e automatizar essas mesmas validações no GitHub Actions.
5. **Ajuste de memória da JVM (`JAVA_OPTS`):** reduzir o heap máximo para `-Xms128m -Xmx320m` no `ConfigMap` para deixar folga dentro do limite de `512Mi` do container e evitar `OOMKilled` sob carga.

Vários detalhes mais especificamente ligados a AWS, Terraform e Helm que entraram nessa revisão ainda estão em fase de estudo e consolidação prática para mim. Pelo limite sugerido de 4 horas e para não entregar configurações que não consegui testar ao vivo, itens mais complexos como Ingress com HTTPS/ACM, remote state no S3, External Secrets e pipeline completo de CD com push para o ECR ficaram documentados aqui no README como próximos passos.
