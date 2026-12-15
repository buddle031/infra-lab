<%@ page session="false" contentType="text/plain; charset=UTF-8" trimDirectiveWhitespaces="true"
    import="java.io.InputStream,java.nio.file.Files,java.nio.file.Paths,java.sql.*,java.util.Properties" %>
<%
    response.setHeader("Cache-Control", "no-store");
    response.setHeader("X-Lab-Backend", "tomcat");
    String method = request.getMethod();
    boolean write = "POST".equals(method);
    if (!write && !"GET".equals(method)) {
        response.setStatus(405);
        response.setHeader("Allow", "GET, POST");
        return;
    }
    String id = request.getParameter("id");
    if (id == null || !id.matches("[a-z0-9-]{1,40}")) {
        response.setStatus(400);
        out.println("invalid probe id");
        return;
    }

    Properties auth = new Properties();
    try (InputStream input = Files.newInputStream(Paths.get("/etc/tomcat/infra-lab.properties"))) {
        auth.load(input);
        Class.forName("org.mariadb.jdbc.Driver");
        String url = "jdbc:mariadb://192.168.77.12:3306/infra_lab?connectTimeout=2500&socketTimeout=4000";
        try (Connection db = DriverManager.getConnection(url, "infra_probe", auth.getProperty("password"))) {
            if (write) {
                try (PreparedStatement statement = db.prepareStatement("INSERT INTO probes (id) VALUES (?)")) {
                    statement.setString(1, id);
                    statement.executeUpdate();
                }
                response.setStatus(201);
                out.println("saved " + id);
            } else {
                try (PreparedStatement statement = db.prepareStatement("SELECT id FROM probes WHERE id = ?")) {
                    statement.setString(1, id);
                    try (ResultSet rows = statement.executeQuery()) {
                        if (rows.next()) {
                            out.println("found " + rows.getString(1));
                        } else {
                            response.setStatus(404);
                            out.println("missing " + id);
                        }
                    }
                }
            }
        }
    } catch (SQLIntegrityConstraintViolationException duplicate) {
        response.setStatus(409);
        out.println("probe already exists");
    } catch (SQLException failure) {
        application.log("infra-lab SQLState=" + failure.getSQLState() + " code=" + failure.getErrorCode());
        response.setStatus(503);
        out.println("database unavailable");
    } catch (Exception failure) {
        application.log("infra-lab initialization failed: " + failure.getClass().getSimpleName());
        response.setStatus(503);
        out.println("probe unavailable");
    }
%>
