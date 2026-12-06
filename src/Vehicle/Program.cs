using Azure.Monitor.OpenTelemetry.AspNetCore;
using Microsoft.Data.SqlClient;

var builder = WebApplication.CreateBuilder(args);

// Telemetry goes to Application Insights only when the connection string is present (in Azure).
// Locally nothing is sent.
if (!string.IsNullOrEmpty(builder.Configuration["APPLICATIONINSIGHTS_CONNECTION_STRING"]))
{
    builder.Services.AddOpenTelemetry().UseAzureMonitor();
}

builder.Services.AddProblemDetails();

var app = builder.Build();
app.UseExceptionHandler();

app.MapGet("/health", () => Results.Ok(new { status = "ok" }));

// DEMO_SECRET comes from a Key Vault reference in Azure. Only its length is returned, never the value.
app.MapGet("/secret-length", (IConfiguration config) =>
{
    var secret = config["DEMO_SECRET"];
    return secret is null
        ? Results.Problem(statusCode: 503, title: "DEMO_SECRET is not configured")
        : Results.Ok(new { length = secret.Length });
});

// In Azure the connection string uses "Authentication=Active Directory Managed Identity": no password.
// Locally it uses Windows authentication against a local SQL Server: also no password.
app.MapGet("/sql-version", async (IConfiguration config, CancellationToken ct) =>
{
    var connectionString = config.GetConnectionString("Sql");
    if (string.IsNullOrEmpty(connectionString))
        return Results.Problem(statusCode: 503, title: "ConnectionStrings:Sql is not configured");

    await using var connection = new SqlConnection(connectionString);
    await connection.OpenAsync(ct);
    await using var command = new SqlCommand("SELECT @@VERSION, SUSER_SNAME(), DB_NAME();", connection);
    await using var reader = await command.ExecuteReaderAsync(ct);
    await reader.ReadAsync(ct);
    return Results.Ok(new
    {
        version = reader.GetString(0).Split('\n')[0].Trim(),
        login = reader.GetString(1),
        database = reader.GetString(2),
    });
});

app.Run();
