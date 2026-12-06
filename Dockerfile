FROM mcr.microsoft.com/dotnet/sdk:10.0 AS build
WORKDIR /src
COPY src/Vehicle/Vehicle.csproj src/Vehicle/
RUN dotnet restore src/Vehicle/Vehicle.csproj
COPY src/ src/
RUN dotnet publish src/Vehicle/Vehicle.csproj -c Release -o /app --no-restore

# Chiseled "extra" variant: no shell, non-root, but with ICU and time zone data, which Microsoft.Data.SqlClient uses.
FROM mcr.microsoft.com/dotnet/aspnet:10.0-noble-chiseled-extra
WORKDIR /app
COPY --from=build /app .
EXPOSE 8080
ENTRYPOINT ["dotnet", "Vehicle.dll"]
