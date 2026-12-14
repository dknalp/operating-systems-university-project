using Npgsql;

var builder = WebApplication.CreateBuilder(args);

var connectionString = builder.Configuration.GetConnectionString("Main")
    ?? throw new InvalidOperationException("Database connection string is missing.");

builder.Services.AddSingleton<NpgsqlDataSource>(
    _ => NpgsqlDataSource.Create(connectionString));

var app = builder.Build();

// Application and database health check
app.MapGet("/health", async (NpgsqlDataSource db) =>
{
    try
    {
        await using var cmd = db.CreateCommand("SELECT 1");
        await cmd.ExecuteScalarAsync();

        return Results.Ok(new { app = "online", database = "online" });
    }
    catch (Exception ex) when (ex is NpgsqlException or TimeoutException)
    {
        return Results.Json(
            new { app = "online", database = "offline" },
            statusCode: 503);
    }
});

// SELECT: List all games
app.MapGet("/api/games", async (NpgsqlDataSource db) =>
{
    var games = new List<Game>();

    await using var cmd = db.CreateCommand(
        "SELECT id, name, price, developer_id FROM games ORDER BY id");

    await using var reader = await cmd.ExecuteReaderAsync();

    while (await reader.ReadAsync())
    {
        games.Add(new Game(
            reader.GetInt32(0),
            reader.GetString(1),
            reader.GetDecimal(2),
            reader.GetInt32(3)));
    }

    return Results.Ok(games);
});

// Parameterized WHERE: Find a game by ID
app.MapGet("/api/games/{id:int}", async (int id, NpgsqlDataSource db) =>
{
    await using var cmd = db.CreateCommand(
        "SELECT id, name, price, developer_id FROM games WHERE id = @id");

    cmd.Parameters.AddWithValue("id", id);

    await using var reader = await cmd.ExecuteReaderAsync();

    if (!await reader.ReadAsync())
        return Results.NotFound(new { message = "Game not found" });

    return Results.Ok(new Game(
        reader.GetInt32(0),
        reader.GetString(1),
        reader.GetDecimal(2),
        reader.GetInt32(3)));
});

// JOIN: List games with developer names
app.MapGet("/api/report", async (NpgsqlDataSource db) =>
{
    var report = new List<GameReport>();

    await using var cmd = db.CreateCommand(@"
        SELECT g.id, g.name, g.price, d.name
        FROM games g
        JOIN developers d ON g.developer_id = d.id
        ORDER BY g.id");

    await using var reader = await cmd.ExecuteReaderAsync();

    while (await reader.ReadAsync())
    {
        report.Add(new GameReport(
            reader.GetInt32(0),
            reader.GetString(1),
            reader.GetDecimal(2),
            reader.GetString(3)));
    }

    return Results.Ok(report);
});

app.Run();

record Game(int Id, string Name, decimal Price, int DeveloperId);
record GameReport(int Id, string Name, decimal Price, string Developer);