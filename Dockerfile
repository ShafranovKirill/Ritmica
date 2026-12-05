FROM hexpm/elixir:1.19.5-erlang-28.4.2-debian-bookworm-20260610-slim AS build

WORKDIR /app
ENV MIX_ENV=prod LANG=C.UTF-8

RUN mix local.hex --force && mix local.rebar --force
COPY mix.exs mix.lock ./
COPY config/ config/
RUN mix deps.get --only prod --check-locked && mix deps.compile

COPY lib/ lib/
COPY priv/ priv/
RUN mix compile --warnings-as-errors && mix release

FROM debian:bookworm-20260918-slim

COPY --from=build /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
RUN sed -i 's|http://deb.debian.org|https://deb.debian.org|g' /etc/apt/sources.list.d/debian.sources \
    && apt-get -o Acquire::Retries=3 update \
    && apt-get -o Acquire::Retries=3 install --no-install-recommends -y ca-certificates imagemagick libncurses6 libssl3 libstdc++6 \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /app
ENV LANG=C.UTF-8 PHX_SERVER=true
COPY --from=build --chown=65532:65532 /app/_build/prod/rel/ritmica/ /app/
USER 65532:65532
EXPOSE 4000
ENTRYPOINT ["/app/bin/ritmica"]
CMD ["start"]
