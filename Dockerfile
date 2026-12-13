# Build multi-stage: um estágio compila o site com Jekyll, o outro só serve o resultado.
#
# A imagem final não tem Ruby, nem Bundler, nem o código-fonte do site — só nginx e os
# arquivos estáticos gerados. Superfície de ataque mínima, coerente com o assunto do blog.
#
# Este Dockerfile é a ÚNICA definição de como o site é compilado: o mesmo comando roda
# aqui e no `bundle exec jekyll build` local. Não existe uma receita para o CI e outra
# para a máquina.

# ---------------------------------------------------------------------------
# Estágio 1 — compilação
# ---------------------------------------------------------------------------
# Debian (slim), não Alpine: o jekyll-sass-converter 3.x usa sass-embedded, que embute um
# binário do Dart compilado contra glibc. Em Alpine (musl) ele falha em tempo de execução,
# e o erro é obscuro. O peso extra fica só neste estágio, que é descartado.
#
# Ruby 4.0, versão exata, junto com o Gemfile.lock. O lock é regerado com esta mesma imagem,
# num pod descartável no cluster (o Mac do autor só tem o Ruby 2.6 do sistema): o passo a
# passo está no README do blog no projeto servidor (config/kubernetes/blog). O lock antigo,
# gerado sob o Ruby 2.6, prendia o build ao Ruby 3.2 (google-protobuf 3.23.4 exigia < 3.3).
#
# Ao subir esta linha, regerar o lock com a mesma imagem e subir os dois juntos.
FROM ruby:4.0.10-slim-trixie AS build

WORKDIR /site

# build-essential só é necessário para gems com extensão nativa (ffi, eventmachine).
RUN apt-get update \
 && apt-get install -y --no-install-recommends build-essential \
 && rm -rf /var/lib/apt/lists/*

# Bundler: o lock declara BUNDLED WITH 4.0.20, que é o bundler que já vem no Ruby 4.0.10.
# Se a imagem acima mudar e trouxer outro bundler, o lock é regerado junto (ver acima), e a
# versão continua casando sem `gem install bundler`.

# Gemfile e lock primeiro, e só depois o resto do site: enquanto as dependências não
# mudarem, esta camada é reaproveitada e o build não refaz o `bundle install`.
COPY Gemfile Gemfile.lock ./

# `--deployment` obriga o Gemfile.lock a ser respeitado à risca: se ele estiver
# desatualizado em relação ao Gemfile, o build FALHA em vez de silenciosamente resolver
# outra versão. É o que faz a imagem ser reprodutível.
#
# O lock declara as plataformas x86_64-linux-gnu, aarch64-linux-gnu, arm64-darwin e ruby.
# Sem a plataforma Linux, o bundle aqui recusa o lock.
RUN bundle config set --local deployment true \
 && bundle config set --local without 'development test' \
 && bundle install

COPY . .

# JEKYLL_ENV=production ativa o que o Jekyll e os plugins tratam como comportamento de
# produção — entre outras coisas, é o que faz o jekyll-seo-tag emitir o bloco de dado
# estruturado completo.
ENV JEKYLL_ENV=production
RUN bundle exec jekyll build --trace

# ---------------------------------------------------------------------------
# Estágio 2 — serviço
# ---------------------------------------------------------------------------
# nginx-unprivileged (imagem oficial do projeto nginx): já roda como UID 101, escuta na 8080 e
# grava o PID em /tmp. Funciona com o sistema de arquivos só leitura do pod, montando emptyDir
# só em /tmp e /var/cache/nginx. Linha estável 1.30, versão e Alpine exatos.
FROM nginx/nginx-unprivileged:1.30.9-alpine3.24

COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=build /site/_site /usr/share/nginx/html

# Documental: quem publica a porta é o Service do Kubernetes.
EXPOSE 8080

# UID numérico, e não o nome: com runAsNonRoot o kubelet precisa de número para provar que o
# usuário não é root. A imagem base já declara USER 101; repetido aqui para ficar explícito.
USER 101

# A imagem base já define o CMD do nginx em foreground.
