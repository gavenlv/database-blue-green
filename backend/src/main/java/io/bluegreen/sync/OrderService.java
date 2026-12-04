package io.bluegreen.sync;

import io.bluegreen.ch.ClickHouseBlueGreenRepository;
import io.bluegreen.domain.OrderRequest;
import io.bluegreen.domain.OrderWriteResult;
import io.bluegreen.pg.PostgresBlueGreenRepository;
import org.springframework.stereotype.Service;

@Service
public class OrderService {

    private final PostgresBlueGreenRepository postgres;
    private final ClickHouseBlueGreenRepository clickHouse;

    public OrderService(PostgresBlueGreenRepository postgres, ClickHouseBlueGreenRepository clickHouse) {
        this.postgres = postgres;
        this.clickHouse = clickHouse;
    }

    public OrderWriteResult create(OrderRequest request) {
        long pgId = postgres.writeOrder(request);
        ClickHouseBlueGreenRepository.ChWriteResult ch = clickHouse.writeOrder(request);
        return new OrderWriteResult(pgId, ch.id(), ch.version(), ch.createdAt());
    }
}
