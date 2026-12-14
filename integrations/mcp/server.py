from mcp.server import MCPServer
from mcp.server.mcpserver.exceptions import ToolError

mcp = MCPServer("Sumar")


@mcp.tool()
def sumar(numero_1: int, numero_2: int) -> int:
    """Recibe dos numeros enteros y devuelve la suma de ambos"""
    return numero_1 + numero_2


if __name__ == "__main__":
    mcp.run()
